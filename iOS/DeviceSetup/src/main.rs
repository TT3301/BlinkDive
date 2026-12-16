//! Creates a new owner-approved USB pairing for BlinkDive.
//! Never reads an existing pairing file or requests an Apple account.
use idevice::{
    IdeviceService,
    services::lockdown::LockdownClient,
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection},
};
use std::{
    fs::OpenOptions,
    io::{self, Write},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    time::Duration,
};
use uuid::Uuid;

async fn pair() -> Result<(), &'static str> {
    let mut link = UsbmuxdConnection::default()
        .await
        .map_err(|_| "无法连接 USB 服务。请在 Finder 中确认 iPhone 可见。")?;
    let devices = link.get_devices().await.map_err(|_| "无法列出设备。")?;
    let mut cables = devices
        .into_iter()
        .filter(|d| d.connection_type == Connection::Usb);
    let device = cables.next().ok_or("请连接一台已解锁的 iPhone。")?;
    if cables.next().is_some() {
        return Err("请只连接要配对的一台 iPhone。");
    }
    let service = device.to_provider(UsbmuxdAddr::default(), "BlinkDive Setup");
    let mut phone = LockdownClient::connect(&service)
        .await
        .map_err(|_| "请解锁 iPhone 后重试。")?;
    let kind = phone
        .get_value(Some("ProductType"), None)
        .await
        .map_err(|_| "无法读取设备类型，请先解锁。")?;
    let model = kind
        .as_string()
        .filter(|v| v.starts_with("iPhone"))
        .ok_or("请选择 iPhone。")?;
    println!("已发现 {model}。此操作会创建新的本地配对文件。仅在自己的 iPhone 和 Mac 上使用。");
    print!("在此输入 YES，然后在 iPhone 上确认信任。其他输入将取消。 ");
    io::stdout().flush().ok();
    let mut input = String::new();
    io::stdin()
        .read_line(&mut input)
        .map_err(|_| "无法读取输入。")?;
    if input.trim() != "YES" {
        return Err("已取消，未请求配对。");
    }
    let buid = link.get_buid().await.map_err(|_| "无法初始化 USB 配对。")?;
    let record = tokio::time::timeout(
        Duration::from_secs(100),
        phone.pair(
            Uuid::new_v4().to_string().to_uppercase(),
            buid,
            Some("BlinkDive Setup"),
        ),
    )
    .await
    .map_err(|_| "等待信任超时。")?
    .map_err(|_| "配对未获批准或未完成。")?;
    phone
        .start_session(&record)
        .await
        .map_err(|_| "无法验证配对，未保存。")?;
    let bytes = record.serialize().map_err(|_| "配对记录无效。")?;
    let folder = std::env::temp_dir().join(format!("BlinkDive-{}", Uuid::new_v4()));
    std::fs::DirBuilder::new()
        .mode(0o700)
        .create(&folder)
        .map_err(|_| "无法创建本地私有目录。")?;
    let path = folder.join("BlinkDive.mobiledevicepairing");
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .map_err(|_| "无法创建配对文件。")?;
    file.write_all(&bytes).map_err(|_| "无法写入配对文件。")?;
    file.sync_all().map_err(|_| "保存失败。")?;
    println!(
        "配对成功。请用隔空投送发送到自己的 iPhone，保存到“我的 iPhone”，再在 BlinkDive › 控制环境导入。不要上传或发送给任何人。"
    );
    #[cfg(target_os = "macos")]
    let _ = std::process::Command::new("open")
        .arg("-R")
        .arg(&path)
        .status();
    println!("本地临时文件位置为 {}", path.display());
    println!("导入后请删除手机文件 App 中的副本。现在按回车删除 Mac 上的临时文件。");
    let mut done = String::new();
    let _ = io::stdin().read_line(&mut done);
    std::fs::remove_file(&path).map_err(|_| "请手动删除临时文件。")?;
    let _ = std::fs::remove_dir(&folder);
    Ok(())
}

#[tokio::main]
async fn main() {
    if let Err(message) = pair().await {
        eprintln!("{message}");
        std::process::exit(1)
    }
}
