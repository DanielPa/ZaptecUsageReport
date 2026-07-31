using System.Reflection;

namespace ZaptecUsageReport;

/// <summary>
/// Build-time provenance, so a generated report can be traced back to the exact
/// source it came from. The commit is stamped into the assembly by the
/// StampGitCommit target in ZaptecUsageReport.csproj.
/// </summary>
public static class BuildInfo
{
    public const string RepositoryUrl = "https://github.com/DanielPa/ZaptecUsageReport";

    /// <summary>
    /// Short git commit the assembly was built from, suffixed with "-dirty" when the
    /// working tree had uncommitted changes. "unknown" when built outside a git checkout.
    /// </summary>
    public static string Commit { get; } =
        typeof(BuildInfo).Assembly
            .GetCustomAttributes<AssemblyMetadataAttribute>()
            .FirstOrDefault(a => a.Key == "GitCommit")?.Value is { Length: > 0 } commit
            ? commit
            : "unknown";
}
