using HomeLab.Pulse.Api.Visitors;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Telemetry.Persistence;

internal sealed class TelemetryDbContext(DbContextOptions<TelemetryDbContext> options) : DbContext(options)
{
    public DbSet<TelemetrySample> Samples => Set<TelemetrySample>();

    public DbSet<Visitor> Visitors => Set<Visitor>();

    public DbSet<OwnerAddress> OwnerAddresses => Set<OwnerAddress>();

    public DbSet<VisitorTotals> VisitorTotals => Set<VisitorTotals>();

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        var sample = modelBuilder.Entity<TelemetrySample>();
        sample.ToTable("TelemetrySamples");
        sample.HasKey(item => new { item.AgentId, item.SampleId });
        sample.Property(item => item.AgentId).HasMaxLength(32);
        sample.HasIndex(item => new { item.AgentId, item.ObservedAtUtcTicks });
        sample.HasIndex(item => item.ObservedAtUtcTicks);

        var revision = modelBuilder.Entity<DashboardRevision>();
        revision.ToTable("DashboardRevision");
        revision.HasKey(item => item.Id);
        revision.HasData(new DashboardRevision { Id = 1, Value = 0 });

        var visitor = modelBuilder.Entity<Visitor>();
        visitor.ToTable("Visitors");
        visitor.HasKey(item => item.Address);
        visitor.Property(item => item.Address).HasMaxLength(45);
        visitor.Property(item => item.Client).HasMaxLength(ClientSummary.MaxLabelLength);
        visitor.HasIndex(item => item.LastSeenUtcTicks);

        var owner = modelBuilder.Entity<OwnerAddress>();
        owner.ToTable("OwnerAddresses");
        owner.HasKey(item => item.Address);
        owner.Property(item => item.Address).HasMaxLength(45);

        var totals = modelBuilder.Entity<VisitorTotals>();
        totals.ToTable("VisitorTotals");
        totals.HasKey(item => item.Id);
        totals.HasData(new VisitorTotals { Id = VisitorStore.VisitorTotalsRow, Counted = 0, StartedUtcTicks = 0 });
    }
}
