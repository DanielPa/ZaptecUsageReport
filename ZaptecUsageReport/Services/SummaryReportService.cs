using ZaptecUsageReport.Models;

namespace ZaptecUsageReport.Services;

/// <summary>
/// Builds the per-user summary that the legacy /api/chargehistory/installationreport
/// endpoint used to return, aggregated in code from the archived sessions instead.
/// </summary>
public static class SummaryReportService
{
    public static List<UserChargeReport> AggregateByUser(IEnumerable<ChargeSession> sessions) =>
        sessions
            .GroupBy(session => session.UserId)
            .Select(group => new UserChargeReport
            {
                UserDetails = new UserDetails
                {
                    Id = Guid.TryParse(group.Key, out var userId) ? userId : Guid.Empty,
                    FullName = group.First().UserFullName,
                    Email = group.First().UserEmail,
                },
                TotalChargeSessionCount = group.Count(),
                TotalChargeSessionEnergy = group.Sum(session => session.Energy),
                TotalChargeSessionDuration = group.Sum(session => (session.EndDateTime - session.StartDateTime).TotalSeconds),
            })
            .OrderByDescending(user => user.TotalChargeSessionEnergy)
            .ToList();
}
