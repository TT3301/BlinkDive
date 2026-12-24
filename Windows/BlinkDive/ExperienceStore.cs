using System.IO;
namespace BlinkDive;
internal static class ExperienceStore
{
    internal static byte[] ReadBounded(string path)
    {
        using var stream=File.OpenRead(path);
        if(stream.Length>DesktopExperience.ArchiveMaxBytes || stream.Length==0) throw new InvalidDataException("Invalid archive size.");
        byte[] bytes=new byte[checked((int)stream.Length)];stream.ReadExactly(bytes);
        if(stream.ReadByte()!=-1) throw new InvalidDataException("File changed while reading.");
        return bytes;
    }
    internal static void SaveAtomic(string path,byte[] data)
    {
        string folder=Path.GetDirectoryName(path) ?? throw new IOException("Missing directory.");
        Directory.CreateDirectory(folder);
        string temp=Path.Combine(folder,Guid.NewGuid().ToString("N")+".tmp");
        try { File.WriteAllBytes(temp,data);File.Move(temp,path,overwrite:true); }
        finally { if(File.Exists(temp)) File.Delete(temp); }
    }
}
