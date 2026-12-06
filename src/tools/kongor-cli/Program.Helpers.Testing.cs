// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
// TAO (Together As One) MCP & Kongor CLI -- Created by guccidonut (https://github.com/guccid0nut/PKV)

using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Xml.Linq;
using Kongor.Cli.Infrastructure;
using Kongor.Core.Configuration;
using Spectre.Console;

namespace Kongor.Cli;

public static partial class Program
{
    /// <summary>
    /// Unified test harness with 100% parity with legacy <c>kongor.ps1 test</c>:
    /// supports <c>sln-filters/Kongor.UnitTests.slnf</c> (<c>-maxcpucount:4 -nodereuse:false</c>, Workstation GC),
    /// <c>scripts/Invoke-KongorTestLock.ps1</c>, <c>GITHUB_ACTIONS</c> <c>Category!=Manual&amp;Category!=LocalOnly</c>,
    /// <c>tests/coverage.runsettings</c> + ReportGenerator HTML/Markdown summaries, <c>test soak</c>, and the zero-test guard.
    /// </summary>
    internal static int RunTests(
        string target,
        bool noBuild,
        bool coverage,
        string? filter,
        string? verbosity,
        bool all = false,
        bool headless = false,
        string? configuration = null)
    {
        string repo = CliRuntimeContext.RequireSourceWorkspace().Root;
        string lower = (target ?? "all").Trim().ToLowerInvariant();
        if (lower is "--all")
        {
            lower = "all";
            all = true;
        }

        if (lower is "soak" or "endurance")
        {
            AnsiConsole.MarkupLine("[bold cyan]⏱️  Executing Endurance & Memory Leak Soak Test (scripts/qa/run-soak-test.ps1)...[/]");
            return RunPowerShellScript("scripts/qa/run-soak-test.ps1", []);
        }

        AnsiConsole.MarkupLine(
            $"[bold cyan]\U0001F9EA Executing ProjectKongor Test Harness (Target: [yellow]{Markup.Escape(lower)}[/], Config: [yellow]{Markup.Escape(configuration ?? "default")}[/], NoBuild: [yellow]{noBuild}[/], Coverage: [yellow]{coverage}[/])...[/]");

        bool isGitHubActions = string.Equals(
            Environment.GetEnvironmentVariable("GITHUB_ACTIONS"),
            "true",
            StringComparison.OrdinalIgnoreCase);

        string testsRoot = Path.Combine(repo, "tests");
        string unitSlnf = Path.Combine(repo, "sln-filters", "Kongor.UnitTests.slnf");
        bool useUnitSlnf = lower == "unit" && File.Exists(unitSlnf);
        List<string> projectTargets = [];

        if (useUnitSlnf)
        {
            if (isGitHubActions && TryReadSlnfProjects(unitSlnf, repo, out List<string> slnfProjects) && slnfProjects.Count > 0)
            {
                projectTargets.AddRange(slnfProjects);
            }
            else
            {
                projectTargets.Add(unitSlnf);
            }
        }
        else if (lower is "all" || string.IsNullOrWhiteSpace(target))
        {
            projectTargets.Add(Path.Combine(repo, "ProjectKongor.slnx"));
        }
        else if (lower is "unit" or "integration" or "performance" or "perf" or "load" or "gui" or "adversarial" or "e2e")
        {
            string subFolder = lower == "perf" ? "performance" : lower;
            string subPath = Path.Combine(testsRoot, subFolder);
            if (Directory.Exists(subPath))
            {
                projectTargets.AddRange(Directory.GetFiles(subPath, "*.csproj", SearchOption.AllDirectories));
            }
        }
        else
        {
            string[] matches = Directory.Exists(testsRoot)
                ? Directory.GetFiles(testsRoot, $"*{target}*.csproj", SearchOption.AllDirectories)
                : [];
            if (matches.Length > 0)
            {
                projectTargets.AddRange(matches);
            }
            else
            {
                projectTargets.Add(target!);
            }
        }

        if (projectTargets.Count == 0)
        {
            AnsiConsole.MarkupLine($"[yellow]No test projects found matching target '{Markup.Escape(target ?? string.Empty)}'.[/]");
            return 0;
        }

        string? effectiveFilter = filter;
        if (string.IsNullOrWhiteSpace(effectiveFilter) && !all)
        {
            effectiveFilter = isGitHubActions
                ? "Category!=Manual&Category!=LocalOnly"
                : "Category!=Manual";
        }

        string effectiveVerbosity = !string.IsNullOrWhiteSpace(verbosity)
            ? verbosity
            : (useUnitSlnf ? "minimal" : "quiet");

        string runSettingsPath = Path.Combine(repo, "tests", "coverage.runsettings");
        string testResultsRoot = Path.Combine(repo, "TestResults");
        string coverageResultsDir = Path.Combine(testResultsRoot, "coverage");
        string effectiveResultsDir = coverage ? coverageResultsDir : testResultsRoot;
        Directory.CreateDirectory(effectiveResultsDir);
        string testLockScript = Path.Combine(repo, "scripts", "Invoke-KongorTestLock.ps1");

        Stopwatch sw = Stopwatch.StartNew();
        int totalPassed = 0;
        int totalFailed = 0;
        int totalSkipped = 0;
        int totalCount = 0;
        int projectCount = 0;
        int overallExitCode = 0;

        foreach (string projTarget in projectTargets)
        {
            Dictionary<string, DateTime> preExistingTrxMtimeUtc = new(StringComparer.OrdinalIgnoreCase);
            if (Directory.Exists(effectiveResultsDir))
            {
                foreach (string existingTrx in Directory.GetFiles(effectiveResultsDir, "*.trx", SearchOption.AllDirectories))
                {
                    preExistingTrxMtimeUtc[existingTrx] = File.GetLastWriteTimeUtc(existingTrx);
                }
            }

            bool targetIsSlnf = projTarget.EndsWith(".slnf", StringComparison.OrdinalIgnoreCase);
            List<string> dotnetArgs = BuildDotnetTestArguments(
                projTarget,
                targetIsSlnf,
                noBuild,
                coverage,
                runSettingsPath,
                effectiveResultsDir,
                effectiveFilter,
                effectiveVerbosity,
                configuration,
                isGitHubActions);

            string joinedDotnetArgs = string.Join(" ", dotnetArgs);
            ProcessStartInfo psi;
            if (File.Exists(testLockScript))
            {
                string shellExe = OperatingSystem.IsWindows() ? "powershell.exe" : "pwsh";
                psi = new ProcessStartInfo
                {
                    FileName = shellExe,
                    Arguments = $"-NoProfile -ExecutionPolicy Bypass -File \"{testLockScript}\" -Owner \"cli-test-{Environment.ProcessId}\" -- dotnet {joinedDotnetArgs}",
                    WorkingDirectory = repo,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = System.Text.Encoding.UTF8,
                    StandardErrorEncoding = System.Text.Encoding.UTF8
                };
            }
            else
            {
                psi = new ProcessStartInfo
                {
                    FileName = "dotnet",
                    Arguments = joinedDotnetArgs,
                    WorkingDirectory = repo,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = System.Text.Encoding.UTF8,
                    StandardErrorEncoding = System.Text.Encoding.UTF8
                };
            }

            psi.Environment[KongorWorkspaceResolver.EnvKongorRoot] = repo;
            psi.Environment[KongorWorkspaceResolver.EnvRepoRoot] = repo;
            psi.Environment[KongorWorkspaceResolver.EnvCallerCwd] = CliRuntimeContext.InvocationCwd;
            if (useUnitSlnf)
            {
                psi.Environment["DOTNET_gcServer"] = "0";
                psi.Environment["MSBUILDDISABLENODEREUSE"] = "1";
            }

            List<string> capturedStdoutLines = [];
            object stdoutLock = new();

            try
            {
                using Process proc = new() { StartInfo = psi };
                proc.OutputDataReceived += (_, e) =>
                {
                    if (e.Data == null) return;
                    Console.WriteLine(e.Data);
                    lock (stdoutLock)
                    {
                        capturedStdoutLines.Add(e.Data);
                    }
                };
                proc.ErrorDataReceived += (_, e) =>
                {
                    if (e.Data != null) Console.Error.WriteLine(e.Data);
                };

                proc.Start();
                proc.BeginOutputReadLine();
                proc.BeginErrorReadLine();
                proc.WaitForExit();
                if (proc.ExitCode != 0)
                {
                    overallExitCode = proc.ExitCode;
                }

                string[] newTrxFiles = Directory.Exists(effectiveResultsDir)
                    ? Directory.GetFiles(effectiveResultsDir, "*.trx", SearchOption.AllDirectories)
                        .Where(p => !preExistingTrxMtimeUtc.TryGetValue(p, out DateTime prevUtc) || File.GetLastWriteTimeUtc(p) > prevUtc)
                        .ToArray()
                    : [];

                TestRunCounts counts = newTrxFiles.Length > 0
                    ? ParseTrxFiles(newTrxFiles)
                    : default;

                if (counts.ProjectRuns == 0)
                {
                    counts = ParseTestRunSummaryLines(capturedStdoutLines);
                }

                totalFailed += counts.Failed;
                totalPassed += counts.Passed;
                totalSkipped += counts.Skipped;
                totalCount += counts.Total;
                projectCount += counts.ProjectRuns;
            }
            catch (Exception ex)
            {
                AnsiConsole.MarkupLine($"[bold red]Failed to execute dotnet test on {Markup.Escape(projTarget)}:[/] {Markup.Escape(ex.Message)}");
                overallExitCode = -1;
            }
        }

        sw.Stop();

        if (totalFailed == 0 && totalPassed > 0 && overallExitCode == 0)
        {
            AnsiConsole.WriteLine();
            for (int i = 0; i < 3; i++)
            {
                AnsiConsole.MarkupLine(WinnerBannerMarkup);
            }
            AnsiConsole.WriteLine();
            string projSummary = projectCount > 0 ? $" across {projectCount} projects" : "";
            AnsiConsole.MarkupLine(
                $"[bold rgb(57,255,20)]  \u2728 Total Tests: [white]{totalPassed:N0}[/] passed ([grey]{totalFailed} failed, {totalSkipped} skipped{projSummary}[/]) | Total Duration: [white]{sw.Elapsed.TotalSeconds:F2}s[/][/]");
        }
        else
        {
            AnsiConsole.WriteLine();
            AnsiConsole.MarkupLine(
                $"[bold red]  \u274C Test Failures Detected: [white]{totalFailed:N0}[/] failed, [white]{totalPassed:N0}[/] passed out of [white]{totalCount:N0}[/] tests | Total Duration: [white]{sw.Elapsed.TotalSeconds:F2}s[/][/]");

            // Zero-test guard (matches kongor.ps1 parity): 0 tests executed must never silently succeed
            if (totalPassed == 0 && overallExitCode == 0)
            {
                AnsiConsole.MarkupLine(
                    "[bold red]✗ Zero-test guard:[/] 0 tests executed across target projects. " +
                    "Check --filter or run [yellow]kongor test <target> --build[/].");
                overallExitCode = 1;
            }
        }

        if (coverage)
        {
            AnsiConsole.MarkupLine("[bold cyan]📊 Generating Code Coverage Report via ReportGenerator...[/]");
            _ = RunProcess("dotnet", "tool restore", repo);
            string coverageGlob = Path.Combine(repo, "TestResults", "coverage", "**", "coverage.cobertura.xml");
            string coverageReportDir = Path.Combine(repo, "TestResults", "coverage-report");
            _ = RunProcess(
                "dotnet",
                $"tool run reportgenerator -reports:\"{coverageGlob}\" -targetdir:\"{coverageReportDir}\" -sourcedirs:\"{repo}\" -reporttypes:\"Html;MarkdownSummaryGithub\"",
                repo);
            string indexPath = Path.Combine(coverageReportDir, "index.html");
            if (File.Exists(indexPath))
            {
                AnsiConsole.MarkupLine($"[bold green]✓ Code Coverage Report generated:[/] [white]{Markup.Escape(indexPath)}[/]");
                bool isCi = string.Equals(Environment.GetEnvironmentVariable("GITHUB_ACTIONS"), "true", StringComparison.OrdinalIgnoreCase);
                if (!isCi && !headless)
                {
                    try { Process.Start(new ProcessStartInfo(indexPath) { UseShellExecute = true }); }
                    catch { /* headless shell without browser handler */ }
                }
            }
        }

        return overallExitCode;
    }

    internal readonly record struct TestRunCounts(int Passed, int Failed, int Skipped, int Total, int ProjectRuns);

    internal static bool TryReadSlnfProjects(string slnfPath, string repoRoot, out List<string> resolvedProjects)
    {
        resolvedProjects = [];
        try
        {
            using System.Text.Json.JsonDocument doc = System.Text.Json.JsonDocument.Parse(File.ReadAllText(slnfPath));
            if (doc.RootElement.TryGetProperty("solution", out System.Text.Json.JsonElement solEl) &&
                solEl.TryGetProperty("projects", out System.Text.Json.JsonElement projsEl) &&
                projsEl.ValueKind == System.Text.Json.JsonValueKind.Array)
            {
                foreach (System.Text.Json.JsonElement item in projsEl.EnumerateArray())
                {
                    string? rawRel = item.GetString();
                    if (string.IsNullOrWhiteSpace(rawRel))
                    {
                        continue;
                    }

                    string normalizedRel = rawRel.Trim()
                        .Replace('\\', Path.DirectorySeparatorChar)
                        .Replace('/', Path.DirectorySeparatorChar);
                    string candidate = Path.Combine(repoRoot, normalizedRel);
                    if (File.Exists(candidate))
                    {
                        resolvedProjects.Add(candidate);
                    }
                }
            }

            return resolvedProjects.Count > 0;
        }
        catch
        {
            resolvedProjects.Clear();
            return false;
        }
    }

    internal static List<string> BuildDotnetTestArguments(
        string projTarget,
        bool useUnitSlnf,
        bool noBuild,
        bool coverage,
        string runSettingsPath,
        string resultsDir,
        string? effectiveFilter,
        string effectiveVerbosity,
        string? configuration,
        bool isCi = false)
    {
        List<string> dotnetArgs = ["test", $"\"{projTarget}\"", "--nologo"];
        if (!string.IsNullOrWhiteSpace(configuration))
        {
            dotnetArgs.Add($"-c {configuration.Trim()}");
        }
        if (useUnitSlnf)
        {
            dotnetArgs.Add("-m");
        }
        if (noBuild)
        {
            dotnetArgs.Add("--no-build");
        }
        if (isCi)
        {
            dotnetArgs.Add("--blame-hang-timeout 90s");
        }
        if (coverage)
        {
            if (File.Exists(runSettingsPath))
            {
                dotnetArgs.Add($"--settings \"{runSettingsPath}\"");
            }
            dotnetArgs.Add("--collect:\"XPlat Code Coverage\"");
        }
        dotnetArgs.Add($"--results-directory \"{resultsDir}\"");
        dotnetArgs.Add("--logger \"trx\"");
        if (!string.IsNullOrWhiteSpace(effectiveFilter))
        {
            dotnetArgs.Add($"--filter \"{effectiveFilter}\"");
        }
        dotnetArgs.Add($"-v {effectiveVerbosity}");
        return dotnetArgs;
    }

    internal static TestRunCounts ParseTrxFiles(IEnumerable<string> trxFilePaths)
    {
        int passed = 0;
        int failed = 0;
        int skipped = 0;
        int total = 0;
        int runs = 0;

        foreach (string trxPath in trxFilePaths)
        {
            try
            {
                XDocument doc = XDocument.Load(trxPath);
                XElement? counters = doc.Descendants().FirstOrDefault(static e => e.Name.LocalName == "Counters");
                if (counters == null) continue;

                int t = int.TryParse(counters.Attribute("total")?.Value, out int tv) ? tv : 0;
                int p = int.TryParse(counters.Attribute("passed")?.Value, out int pv) ? pv : 0;
                int f = (int.TryParse(counters.Attribute("failed")?.Value, out int fv) ? fv : 0) +
                        (int.TryParse(counters.Attribute("error")?.Value, out int ev) ? ev : 0) +
                        (int.TryParse(counters.Attribute("timeout")?.Value, out int tov) ? tov : 0) +
                        (int.TryParse(counters.Attribute("aborted")?.Value, out int av) ? av : 0);
                int notExec = int.TryParse(counters.Attribute("notExecuted")?.Value, out int nev) ? nev : Math.Max(0, t - p - f);

                passed += p;
                failed += f;
                skipped += notExec;
                total += t;
                runs++;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[kongor] [WARN] Failed to parse TRX file '{trxPath}': {ex.Message}");
            }
        }

        return new TestRunCounts(passed, failed, skipped, total, runs);
    }

    internal static TestRunCounts ParseTestRunSummaryLines(IReadOnlyList<string> lines)
    {
        int passed = 0;
        int failed = 0;
        int skipped = 0;
        int total = 0;
        int runs = 0;

        bool inVerboseBlock = false;
        int blockTotal = 0;
        int blockPassed = 0;
        int blockFailed = 0;
        int blockSkipped = 0;

        void FlushVerboseBlock()
        {
            if (!inVerboseBlock) return;
            passed += blockPassed;
            failed += blockFailed;
            skipped += blockSkipped;
            total += blockTotal;
            runs++;
            inVerboseBlock = false;
            blockTotal = 0;
            blockPassed = 0;
            blockFailed = 0;
            blockSkipped = 0;
        }

        foreach (string line in lines)
        {
            Match compact = TestSummaryRegex().Match(line);
            if (compact.Success)
            {
                FlushVerboseBlock();
                failed += int.Parse(compact.Groups[1].Value);
                passed += int.Parse(compact.Groups[2].Value);
                skipped += int.Parse(compact.Groups[3].Value);
                total += int.Parse(compact.Groups[4].Value);
                runs++;
                continue;
            }

            Match mTotal = VerboseTotalTestsRegex().Match(line);
            if (mTotal.Success)
            {
                FlushVerboseBlock();
                inVerboseBlock = true;
                blockTotal = int.Parse(mTotal.Groups[1].Value);
                continue;
            }

            if (inVerboseBlock)
            {
                Match mPassed = VerbosePassedTestsRegex().Match(line);
                if (mPassed.Success)
                {
                    blockPassed = int.Parse(mPassed.Groups[1].Value);
                    continue;
                }

                Match mFailed = VerboseFailedTestsRegex().Match(line);
                if (mFailed.Success)
                {
                    blockFailed = int.Parse(mFailed.Groups[1].Value);
                    continue;
                }

                Match mSkipped = VerboseSkippedTestsRegex().Match(line);
                if (mSkipped.Success)
                {
                    blockSkipped = int.Parse(mSkipped.Groups[1].Value);
                    continue;
                }

                if (line.Contains("Total time:", StringComparison.OrdinalIgnoreCase) ||
                    string.IsNullOrWhiteSpace(line))
                {
                    FlushVerboseBlock();
                }
            }
        }

        FlushVerboseBlock();
        return new TestRunCounts(passed, failed, skipped, total, runs);
    }

    [GeneratedRegex(@"^\s*Total tests:\s*(\d+)\s*$", RegexOptions.IgnoreCase)]
    private static partial Regex VerboseTotalTestsRegex();

    [GeneratedRegex(@"^\s*Passed:\s*(\d+)\s*$", RegexOptions.IgnoreCase)]
    private static partial Regex VerbosePassedTestsRegex();

    [GeneratedRegex(@"^\s*Failed:\s*(\d+)\s*$", RegexOptions.IgnoreCase)]
    private static partial Regex VerboseFailedTestsRegex();

    [GeneratedRegex(@"^\s*Skipped:\s*(\d+)\s*$", RegexOptions.IgnoreCase)]
    private static partial Regex VerboseSkippedTestsRegex();
}
