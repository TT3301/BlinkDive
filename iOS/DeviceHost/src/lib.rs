//! Local XCTest host for a user-owned iPhone. The C entry point accepts no
//! network address, arbitrary executable, command line or automation steps.
use idevice::{
    IdeviceService,
    pairing_file::PairingFile,
    provider::TcpProvider,
    services::{
        dvt::xctest::{TestConfig, XCUITestService, listener::XCUITestListener},
        installation_proxy::InstallationProxyClient,
        lockdown::LockdownClient,
        mobile_image_mounter::ImageMounter,
    },
};
use plist::{Dictionary, Value};
use std::{
    ffi::{CStr, c_char},
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::time::{sleep, timeout};

static CANCELLED: AtomicU64 = AtomicU64::new(0);

#[unsafe(no_mangle)]
pub extern "C" fn bd_cancel(job: u64) {
    CANCELLED.fetch_max(job, Ordering::SeqCst);
}

struct NoLogs;
impl XCUITestListener for NoLogs {}

fn runner_id(apps: &[Value]) -> Result<String, i32> {
    let mut found = apps.iter().filter_map(|val| {
        let app = val.as_dictionary()?;
        if app.get("CFBundleExecutable")?.as_string()? != "BlinkDiveUITests-Runner" {
            return None;
        }
        Some(app.get("CFBundleIdentifier")?.as_string()?.to_string())
    });
    let id = found.next().ok_or(7)?;
    if found.next().is_some() {
        return Err(8);
    }
    Ok(id)
}

async fn device(
    pair: PairingFile,
    owner: &str,
    channel: &str,
    job: u64,
    stage: extern "C" fn(u64, i32),
) -> Result<(), i32> {
    let provider = Arc::new(TcpProvider {
        addr: std::net::Ipv4Addr::new(10, 7, 0, 1).into(),
        scope_id: None,
        pairing_file: pair,
        label: "BlinkDive".to_string(),
    });
    stage(job, 3);
    let mut session = timeout(Duration::from_secs(5), LockdownClient::connect(&*provider))
        .await
        .map_err(|_| 3)?
        .map_err(|_| 3)?;
    stage(job, 4);
    timeout(
        Duration::from_secs(7),
        session.start_session(&provider.pairing_file),
    )
    .await
    .map_err(|_| 4)?
    .map_err(|_| 4)?;
    let version = session
        .get_value(Some("ProductVersion"), None)
        .await
        .map_err(|_| 4)?;
    if version
        .as_string()
        .and_then(|s| s.split('.').next()?.parse::<u32>().ok())
        .unwrap_or(0)
        < 17
    {
        return Err(4);
    }
    drop(session);

    stage(job, 5);
    let mut images = ImageMounter::connect(&*provider).await.map_err(|_| 5)?;
    if !images.query_developer_mode_status().await.map_err(|_| 5)? {
        return Err(5);
    }
    stage(job, 6);
    let available = images.lookup_image("Personalized").await.is_ok()
        || images.lookup_image("Developer").await.is_ok()
        || images
            .copy_devices()
            .await
            .unwrap_or_default()
            .iter()
            .any(|d| {
                let kind = d
                    .as_dictionary()
                    .and_then(|v| v.get("ImageType"))
                    .and_then(Value::as_string);
                matches!(kind, Some("Personalized" | "Developer"))
            });
    if !available {
        return Err(6);
    }
    drop(images);

    stage(job, 7);
    let mut installer = InstallationProxyClient::connect(&*provider)
        .await
        .map_err(|_| 7)?;
    // Side-loading may rewrite the two bundle IDs. Only ask for identifiers
    // and executable names. No application list is retained or exported.
    let mut options = Dictionary::new();
    options.insert("ApplicationType".into(), "User".into());
    options.insert(
        "ReturnAttributes".into(),
        Value::Array(vec![
            "CFBundleIdentifier".into(),
            "CFBundleExecutable".into(),
        ]),
    );
    let runner = runner_id(
        &installer
            .browse(Some(Value::Dictionary(options)))
            .await
            .map_err(|_| 7)?,
    )?;
    let mut config = TestConfig::from_installation_proxy(&mut installer, &runner, Some(owner))
        .await
        .map_err(|_| 7)?;
    if config.runner_bundle_executable != "BlinkDiveUITests-Runner" {
        return Err(7);
    }
    drop(installer);
    if channel.is_empty() {
        return Ok(());
    }
    stage(job, 9);
    let stream = channel.strip_prefix("live|");
    let channel = stream.unwrap_or(channel);
    let mut env = Dictionary::new();
    env.insert("BLINK_CHANNEL".into(), Value::String(channel.to_string()));
    config.runner_env = Some(env);
    let service = XCUITestService::new(provider);
    service
        .run(
            config,
            &mut NoLogs,
            Some(Duration::from_secs(if stream.is_some() { 300 } else { 75 })),
        )
        .await
        .map_err(|_| 9)
}

#[unsafe(no_mangle)]
/// # Safety
/// Caller keeps the input bytes and NUL-terminated strings alive while the
/// blocking call runs on a worker thread. Callback never sees pairing data.
pub unsafe extern "C" fn bd_device(
    bytes: *const u8,
    len: usize,
    owner: *const c_char,
    channel: *const c_char,
    job: u64,
    stage: extern "C" fn(u64, i32),
) -> i32 {
    if bytes.is_null() || owner.is_null() || channel.is_null() || !(64..=524288).contains(&len) {
        return 2;
    }
    std::panic::catch_unwind(||{
        let Ok(pair)=PairingFile::from_bytes(unsafe{std::slice::from_raw_parts(bytes,len)}) else{return 2};
        let Ok(owner)=unsafe{CStr::from_ptr(owner)}.to_str() else{return 2};
        let Ok(channel)=unsafe{CStr::from_ptr(channel)}.to_str() else{return 2};
        if job==0{return 0} // Validate before storing the file.
        let Ok(runtime)=tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build() else{return 9};
        let result=runtime.block_on(async {
            let limit=if channel.is_empty(){23}else if channel.starts_with("live|"){330}else{105};
            tokio::select!{
                result=timeout(Duration::from_secs(limit),device(pair,owner,channel,job,stage))=>match result {
                    Ok(Ok(()))=>0, Ok(Err(code))=>code, Err(_)=>10,
                },
                _=async{while CANCELLED.load(Ordering::SeqCst)<job {sleep(Duration::from_millis(100)).await}}=>11,
            }
        });
        runtime.shutdown_timeout(Duration::from_millis(350));
        result
    }).unwrap_or(9)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn app(id: &str, exe: &str) -> Value {
        let mut v = Dictionary::new();
        v.insert("CFBundleIdentifier".into(), id.into());
        v.insert("CFBundleExecutable".into(), exe.into());
        Value::Dictionary(v)
    }
    #[test]
    fn resigning_and_ambiguity() {
        let other = app("another", "Another-Runner");
        let runner = app("changed.by.signer", "BlinkDiveUITests-Runner");
        assert_eq!(runner_id(std::slice::from_ref(&other)), Err(7));
        assert_eq!(
            runner_id(&[other, runner.clone()]),
            Ok("changed.by.signer".into())
        );
        assert_eq!(runner_id(&[runner.clone(), runner]), Err(8));
    }
    #[test]
    fn malformed_pairing_never_connects() {
        extern "C" fn stage(_: u64, _: i32) {
            std::process::abort()
        }
        assert_eq!(
            unsafe {
                bd_device(
                    [0; 128].as_ptr(),
                    128,
                    c"app".as_ptr(),
                    c"".as_ptr(),
                    0,
                    stage,
                )
            },
            2
        );
    }
}
