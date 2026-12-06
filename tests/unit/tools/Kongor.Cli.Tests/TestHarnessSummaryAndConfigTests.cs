// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
// TAO (Together As One) MCP & Kongor CLI -- Created by guccidonut (https://github.com/guccid0nut/PKV)

using FluentAssertions;
using Kongor.Cli.Commands;
using Spectre.Console.Cli;
using Xunit;

namespace Kongor.Cli.Tests;

/// <summary>
/// Regression tests for Kongor.Cli test harness configuration forwarding (-c Release)
/// and VSTest summary extraction across minimal/normal verbosities and TRX reports.
/// </summary>
public sealed class TestHarnessSummaryAndConfigTests : IDisposable
{
    private readonly string _tempDir;

    public TestHarnessSummaryAndConfigTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), "kongor_cli_testharness_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        if (Directory.Exists(_tempDir))
        {
            try { Directory.Delete(_tempDir, recursive: true); }
            catch { }
        }
    }

    [Fact]
    public void BuildDotnetTestArguments_ForwardsConfigurationAndTrxLogger()
    {
        List<string> args = Program.BuildDotnetTestArguments(
            projTarget: @"D:\a\PKV\tests\performance\ASPIRE.Tests.Performance.csproj",
            useUnitSlnf: false,
            noBuild: false,
            coverage: false,
            runSettingsPath: Path.Combine(_tempDir, "coverage.runsettings"),
            resultsDir: Path.Combine(_tempDir, "TestResults"),
            effectiveFilter: "Category!=Manual&Category!=LocalOnly",
            effectiveVerbosity: "normal",
            configuration: "Release");

        args.Should().Contain("-c Release");
        args.Should().Contain("--logger \"trx\"");
        args.Should().Contain("-v normal");
        args.Should().NotContain("--no-build");
    }

    [Fact]
    public void ParseTestRunSummaryLines_ParsesVerboseMultiLineNormalOutput()
    {
        string[] lines =
        [
            "  Passed ASPIRE.Tests.Performance.RequestLoggingMiddlewareTests.TestA [286 ms]",
            "  Passed ASPIRE.Tests.Performance.RequestLoggingMiddlewareTests.TestB [7 ms]",
            "",
            "Test Run Successful.",
            "Total tests: 2",
            "     Passed: 2",
            " Total time: 1.1775 Seconds"
        ];

        Program.TestRunCounts counts = Program.ParseTestRunSummaryLines(lines);

        counts.Total.Should().Be(2);
        counts.Passed.Should().Be(2);
        counts.Failed.Should().Be(0);
        counts.Skipped.Should().Be(0);
        counts.ProjectRuns.Should().Be(1);
    }

    [Fact]
    public void ParseTestRunSummaryLines_ParsesCompactMinimalOutputAcrossMultipleProjects()
    {
        string[] lines =
        [
            "Passed!  - Failed:     0, Passed:    14, Skipped:     1, Total:    15, Duration: 120 ms - A.Tests.dll (net11.0)",
            "Failed!  - Failed:     2, Passed:    38, Skipped:     0, Total:    40, Duration: 1 s - B.Tests.dll (net11.0)"
        ];

        Program.TestRunCounts counts = Program.ParseTestRunSummaryLines(lines);

        counts.Total.Should().Be(55);
        counts.Passed.Should().Be(52);
        counts.Failed.Should().Be(2);
        counts.Skipped.Should().Be(1);
        counts.ProjectRuns.Should().Be(2);
    }

    [Fact]
    public void ParseTrxFiles_ExtractsExactCountersFromTrxXml()
    {
        string trxPath = Path.Combine(_tempDir, "sample.trx");
        File.WriteAllText(
            trxPath,
            """
            <?xml version="1.0" encoding="utf-8"?>
            <TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010">
              <ResultSummary outcome="Completed">
                <Counters total="10" executed="9" passed="8" failed="1" error="0" timeout="0" aborted="0" notExecuted="1" />
              </ResultSummary>
            </TestRun>
            """);

        Program.TestRunCounts counts = Program.ParseTrxFiles([trxPath]);

        counts.Total.Should().Be(10);
        counts.Passed.Should().Be(8);
        counts.Failed.Should().Be(1);
        counts.Skipped.Should().Be(1);
        counts.ProjectRuns.Should().Be(1);
    }

    [Fact]
    public void TryReadSlnfProjects_NormalizesBackslashesCrossPlatform()
    {
        string projDir = Path.Combine(_tempDir, "tests", "unit", "Sample.Tests");
        Directory.CreateDirectory(projDir);
        string projFile = Path.Combine(projDir, "Sample.Tests.csproj");
        File.WriteAllText(projFile, "<Project />");

        string slnfDir = Path.Combine(_tempDir, "sln-filters");
        Directory.CreateDirectory(slnfDir);
        string slnfPath = Path.Combine(slnfDir, "Kongor.UnitTests.slnf");
        File.WriteAllText(
            slnfPath,
            """
            {
              "solution": {
                "path": "..\\ProjectKongor.slnx",
                "projects": [
                  "tests\\unit\\Sample.Tests\\Sample.Tests.csproj",
                  "tests\\unit\\Missing.Tests\\Missing.Tests.csproj"
                ]
              }
            }
            """);

        bool ok = Program.TryReadSlnfProjects(slnfPath, _tempDir, out List<string> resolved);

        ok.Should().BeTrue();
        resolved.Should().ContainSingle().Which.Should().Be(projFile);
    }
}
