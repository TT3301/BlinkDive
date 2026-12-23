using System;
using System.IO;

namespace BlinkDive;

/// <summary>
/// Privacy-first consent keys and user-facing copy for local Codex / ChatGPT credentials.
/// BlinkDive never uploads credentials to any BlinkDive server, analytics service, or third party.
/// </summary>
internal static class CodexPrivacy
{
    public const string ConsentKey = "CodexCredentialConsent";
    public const string VoiceConsentKey = "CodexVoiceAudioConsent";

    public static string CredentialTitle(int lang) => AppUiLocale.T(
        lang,
        "Local Codex credentials (optional)",
        "本機 Codex 憑證（可選）",
        "本地 Codex 凭证（可选）");

    public static string CredentialSummary(int lang) => AppUiLocale.T(
        lang,
        "BlinkDive can reuse your existing Codex sign-in (~/.codex/auth.json) for ChatGPT login and Codex Voice transcription. Credentials stay encrypted locally with Windows DPAPI and are never uploaded to BlinkDive.",
        "BlinkDive 可重複使用這台電腦既有的 Codex 登入（~/.codex/auth.json），用於 ChatGPT 登入與 Codex 語音辨識。憑證只會以 Windows DPAPI 加密儲存在本機，絕不會上傳至 BlinkDive。",
        "BlinkDive 可复用这台电脑已有的 Codex 登录（~/.codex/auth.json），用于 ChatGPT 登录和 Codex 语音识别。凭证仅使用 Windows DPAPI 加密保存在本地，绝不会上传到 BlinkDive。");

    public static string CredentialPurposes(int lang) => AppUiLocale.T(
        lang,
        "Used only for:\n• ChatGPT account login (multi-step planning & answers)\n• Codex Voice (high-accuracy neural transcription)\n\nNever uploaded: BlinkDive has no backend server or telemetry. Tokens are sent only as Authorization headers directly to OpenAI / ChatGPT when you actively use those features.",
        "僅用於以下功能：\n• ChatGPT 帳號登入（多步驟規劃與問答）\n• Codex 語音（高精度神經語音辨識）\n\n絕不上傳：BlinkDive 沒有後端伺服器，也不收集遙測資料。權杖只會在你主動使用這些功能時，作為 Authorization 標頭直接傳送給 OpenAI / ChatGPT。",
        "仅用于以下功能：\n• ChatGPT 账号登录（多步骤规划与问答）\n• Codex 语音（高精度神经语音识别）\n\n绝不上传：BlinkDive 没有后端服务器，也不收集遥测数据。令牌仅在你主动使用这些功能时，作为 Authorization 请求头直接发送给 OpenAI / ChatGPT。");

    public static string VoiceStatement(int lang) => AppUiLocale.T(
        lang,
        "Codex Voice sends microphone audio directly to ChatGPT for transcription only after you opt in. Local offline speech stays on this PC. Audio is never saved or uploaded to BlinkDive.",
        "只有在你明確同意後，Codex 語音才會將麥克風音訊直接傳送到 ChatGPT 進行轉寫。離線語音完全在本機處理。音訊絕不會儲存或上傳至 BlinkDive。",
        "只有在你明确同意后，Codex 语音才会将麦克风音频直接发送到 ChatGPT 进行转写。离线语音完全在本地处理。音频绝不会保存或上传到 BlinkDive。");

    /// <summary>
    /// Checks only whether ~/.codex/auth.json exists on disk. Never reads file contents.
    /// </summary>
    public static bool AuthFileExists(string? userProfilePath = null)
    {
        try
        {
            string home = string.IsNullOrWhiteSpace(userProfilePath)
                ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
                : userProfilePath;
            if (string.IsNullOrWhiteSpace(home)) return false;
            return File.Exists(Path.Combine(home, ".codex", "auth.json"));
        }
        catch (Exception)
        {
            return false;
        }
    }
}
