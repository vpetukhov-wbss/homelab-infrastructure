using System.Net;
using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Visitors;

internal sealed class VisitorStore(TelemetryDbContext database, TimeProvider clock)
{
    // The list shows the latest ten (twenty until 2026-12-23): it is public, and ten tell a reader as much.
    public const int RecentCount = 10;

    // The single row of VisitorTotals.
    public const int VisitorTotalsRow = 1;

    // Long enough for an owner who comes back every few days, short enough that a mobile operator's
    // shared address the owner once had stops hiding strangers.
    public static readonly TimeSpan OwnerMarkLifetime = TimeSpan.FromDays(7);

    // A visitor's address is kept this long after their last visit; the total does not shrink when it goes.
    public static readonly TimeSpan Retention = TimeSpan.FromDays(30);

    // One write transaction. Microsoft.Data.Sqlite begins it IMMEDIATE, so the write lock is taken before
    // the reads: two page loads from one address cannot both insert it, and the total moves once per address.
    public async Task RecordAsync(Visit visit, CancellationToken cancellationToken)
    {
        var now = clock.GetUtcNow().UtcTicks;
        await using var transaction = await database.Database.BeginTransactionAsync(cancellationToken);
        var visitor = await database.Visitors.FindAsync([visit.Address], cancellationToken);
        var mark = await database.OwnerAddresses.FindAsync([visit.Address], cancellationToken);
        var totals = await database.VisitorTotals.SingleAsync(item => item.Id == VisitorTotalsRow, cancellationToken);
        if (visit.FromOwner)
        {
            var until = now + OwnerMarkLifetime.Ticks;
            if (mark is null)
            {
                database.OwnerAddresses.Add(new OwnerAddress { Address = visit.Address, UntilUtcTicks = until });
            }
            else
            {
                mark.UntilUtcTicks = until;
            }

            // Retroactively: what came from this address before the owner's browser reported from it was the owner.
            if (visitor is not null)
            {
                Forget(visitor, totals);
            }
        }
        else if (mark is not null && mark.UntilUtcTicks > now)
        {
            return;
        }
        else if (visitor is null)
        {
            database.Visitors.Add(new Visitor
            {
                Address = visit.Address,
                FirstSeenUtcTicks = now,
                LastSeenUtcTicks = now,
                Visits = 1,
                Client = visit.Client.Label,
                IsBot = visit.Client.IsBot,
            });
            if (!visit.Client.IsBot)
            {
                Count(totals, now);
            }
        }
        else
        {
            visitor.LastSeenUtcTicks = now;
            visitor.Visits = visitor.Visits == int.MaxValue ? int.MaxValue : visitor.Visits + 1;
            // An address once seen with a browser stays a person, and keeps that browser's label.
            if (visitor.IsBot && !visit.Client.IsBot)
            {
                visitor.IsBot = false;
                Count(totals, now);
            }

            if (!visit.Client.IsBot || visitor.IsBot)
            {
                visitor.Client = visit.Client.Label;
            }
        }

        await database.SaveChangesAsync(cancellationToken);
        await transaction.CommitAsync(cancellationToken);
    }

    // Addresses that turned out to be the home's: their rows go, and so does their share of the total.
    public async Task<int> ForgetAsync(IReadOnlyCollection<IPAddress> addresses, CancellationToken cancellationToken)
    {
        var keys = addresses.Select(address => VisitorAddress.Normalize(address).ToString()).ToList();
        if (keys.Count == 0)
        {
            return 0;
        }

        await using var transaction = await database.Database.BeginTransactionAsync(cancellationToken);
        var rows = await database.Visitors.Where(item => keys.Contains(item.Address)).ToListAsync(cancellationToken);
        if (rows.Count == 0)
        {
            return 0;
        }

        var totals = await database.VisitorTotals.SingleAsync(item => item.Id == VisitorTotalsRow, cancellationToken);
        foreach (var row in rows)
        {
            Forget(row, totals);
        }

        await database.SaveChangesAsync(cancellationToken);
        await transaction.CommitAsync(cancellationToken);
        return rows.Count;
    }

    public async Task<VisitorsSnapshot> ReadAsync(IPAddress? viewer, bool masked, CancellationToken cancellationToken)
    {
        var now = clock.GetUtcNow();
        var totals = await database.VisitorTotals.AsNoTracking()
            .SingleAsync(item => item.Id == VisitorTotalsRow, cancellationToken);
        var dayAgo = now.AddDays(-1).UtcTicks;
        var lastDay = await database.Visitors
            .CountAsync(item => !item.IsBot && item.LastSeenUtcTicks > dayAgo, cancellationToken);
        var excluded = viewer is null ? null : VisitorAddress.Normalize(viewer).ToString();
        var recent = await database.Visitors.AsNoTracking()
            .Where(item => excluded == null || item.Address != excluded)
            .OrderByDescending(item => item.LastSeenUtcTicks)
            .ThenBy(item => item.Address)
            .Take(RecentCount)
            .ToListAsync(cancellationToken);

        return new VisitorsSnapshot
        {
            SchemaVersion = 1,
            GeneratedAt = now,
            Total = totals.Counted,
            // The reads are not one snapshot: a visit counted, or an owner's address taken out, between
            // them could show more visitors in the last day than in all. Each counted row is in the total once.
            LastDay = (int)Math.Min(lastDay, totals.Counted),
            CountingSince = totals.StartedUtcTicks > 0 ? new DateTimeOffset(totals.StartedUtcTicks, TimeSpan.Zero) : null,
            Masked = masked,
            Recent = [.. recent.Select(item => new RecentVisitor
            {
                Address = masked ? VisitorAddress.Mask(IPAddress.Parse(item.Address)) : item.Address,
                LastSeen = new DateTimeOffset(item.LastSeenUtcTicks, TimeSpan.Zero),
                Client = item.Client,
                Bot = item.IsBot,
                Visits = item.Visits,
            })],
        };
    }

    // Addresses away for longer than the retention period, and the owner's expired marks.
    public async Task<int> PurgeAsync(CancellationToken cancellationToken)
    {
        var now = clock.GetUtcNow().UtcTicks;
        var cutoff = now - Retention.Ticks;
        var visitors = await database.Visitors
            .Where(item => item.LastSeenUtcTicks < cutoff)
            .ExecuteDeleteAsync(cancellationToken);
        var marks = await database.OwnerAddresses
            .Where(item => item.UntilUtcTicks <= now)
            .ExecuteDeleteAsync(cancellationToken);
        return visitors + marks;
    }

    private void Forget(Visitor visitor, VisitorTotals totals)
    {
        database.Visitors.Remove(visitor);
        if (!visitor.IsBot)
        {
            totals.Counted = Math.Max(0, totals.Counted - 1);
        }
    }

    private static void Count(VisitorTotals totals, long now)
    {
        totals.Counted++;
        if (totals.StartedUtcTicks == 0)
        {
            totals.StartedUtcTicks = now;
        }
    }
}
