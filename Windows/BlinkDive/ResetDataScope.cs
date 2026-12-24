using System.IO;
namespace BlinkDive;
internal static class ResetDataScope
{
    // The caller supplies BlinkDive's own data root, never an installation folder.
    internal static void Clear(string root)
    {
        if (Directory.Exists(root) && File.GetAttributes(root).HasFlag(FileAttributes.ReparsePoint))
            throw new IOException("Cannot safely reset a redirected BlinkDive data root.");
        foreach (string name in new[] { "models", "logs", "Diagnostics", "providers-cache.json", "custom_bar_sticker.png", "experience.bdive", "experience-v1.json", "experience-v1.json.tmp" })
            DeleteEntry(Path.Combine(root,name));
    }
    private static void DeleteEntry(string path)
    {
        FileAttributes attributes;
        try { attributes=File.GetAttributes(path); }
        catch (FileNotFoundException) { return; }
        catch (DirectoryNotFoundException) { return; }
        if (attributes.HasFlag(FileAttributes.Directory))
        {
            if (!attributes.HasFlag(FileAttributes.ReparsePoint))
                foreach (string item in Directory.EnumerateFileSystemEntries(path)) DeleteEntry(item);
            Directory.Delete(path);
        }
        else File.Delete(path);
    }
}
