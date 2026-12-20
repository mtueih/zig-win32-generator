// SPDX-License-Identifier: ISC
using System.Text;

namespace WinmdExporter;

internal static class Program
{
    public static int Main(string[] args)
    {
        if (!Console.IsOutputRedirected)
        {
            Console.OutputEncoding = new UTF8Encoding(false);
        }
        try
        {
            string? manifest = null;
            string? outDir = null;
            string? selfTestRealManifest = null;
            bool selfTest = false;
            bool help = false;

            for (int i = 0; i < args.Length; i++)
            {
                string arg = args[i];
                switch (arg)
                {
                    case "--manifest":
                        if (i + 1 >= args.Length)
                        {
                            Console.Error.WriteLine("error: --manifest requires a path argument");
                            return 2;
                        }
                        manifest = args[++i];
                        break;
                    case "--out":
                        if (i + 1 >= args.Length)
                        {
                            Console.Error.WriteLine("error: --out requires a directory argument");
                            return 2;
                        }
                        outDir = args[++i];
                        break;
                    case "--self-test":
                        selfTest = true;
                        break;
                    case "--self-test-real-manifest":
                        if (i + 1 >= args.Length)
                        {
                            Console.Error.WriteLine("error: --self-test-real-manifest requires a path argument");
                            return 2;
                        }
                        selfTestRealManifest = args[++i];
                        break;
                    case "--help":
                    case "-h":
                        help = true;
                        break;
                    default:
                        Console.Error.WriteLine($"error: unknown argument '{arg}'");
                        PrintUsage(Console.Error);
                        return 2;
                }
            }

            if (help)
            {
                PrintUsage(Console.Out);
                return 0;
            }

            if (selfTest)
            {
                if (manifest is not null || outDir is not null)
                {
                    Console.Error.WriteLine("error: --self-test cannot be combined with --manifest/--out");
                    return 2;
                }
                return SelfTests.RunAll(selfTestRealManifest);
            }

            if (manifest is null || outDir is null)
            {
                Console.Error.WriteLine("error: --manifest and --out are both required");
                PrintUsage(Console.Error);
                return 2;
            }

            List<AssemblyReport> reports = Exporter.Export(manifest, outDir);
            long total = reports.Sum(r => r.RecordCount);
            Console.Out.WriteLine($"exported {reports.Count} assemblies, {total} records -> {Path.GetFullPath(outDir)}");
            foreach (AssemblyReport report in reports)
            {
                Console.Out.WriteLine($"  [{report.Assembly.Index}] {report.Assembly.IdentityKey}: {report.RecordCount} records");
            }
            return 0;
        }
        catch (ExporterException ex)
        {
            Console.Error.WriteLine($"export failed: {ex.Message}");
            return 1;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"export failed: internal error: {ex.GetType().Name}: {ex.Message}");
            return 1;
        }
    }

    private static void PrintUsage(TextWriter writer)
    {
        writer.WriteLine("Usage:");
        writer.WriteLine("  WinmdExporter --manifest <assemblies.json> --out <ir-dir>");
        writer.WriteLine("  WinmdExporter --self-test");
        writer.WriteLine("  WinmdExporter --self-test --self-test-real-manifest <assemblies.json>");
        writer.WriteLine("  WinmdExporter --help");
        writer.WriteLine();
        writer.WriteLine("Exports winmd metadata to deterministic JSON Lines IR (manifest.json + records.jsonl).");
    }
}
