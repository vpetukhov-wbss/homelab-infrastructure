using HomeLab.Pulse.Api.Dashboard.Sites;
using HomeLab.Pulse.Api.Visitors;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Telemetry.Persistence;

internal sealed class TelemetryDbContext(DbContextOptions<TelemetryDbContext> options) : DbContext(options)
{
    public DbSet<TelemetrySample> Samples => Set<TelemetrySample>();

    public DbSet<Visitor> Visitors => Set<Visitor>();

    public DbSet<OwnerAddress> OwnerAddresses => Set<OwnerAddress>();

    public DbSet<VisitorTotals> VisitorTotals => Set<VisitorTotals>();

    public DbSet<SiteCheck> SiteChecks => Set<SiteCheck>();

    public DbSet<SiteDay> SiteDays => Set<SiteDay>();

    public DbSet<SiteBreak> SiteBreaks => Set<SiteBreak>();

    public DbSet<SiteTraffic> SiteTraffic => Set<SiteTraffic>();

    public DbSet<SiteTrafficDay> SiteTrafficDays => Set<SiteTrafficDay>();

    public DbSet<SiteVisitCountry> SiteVisitCountries => Set<SiteVisitCountry>();

    public DbSet<SiteCountedMinute> SiteCountedMinutes => Set<SiteCountedMinute>();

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

        // Two million rows in 35 days: the migration makes it WITHOUT ROWID, which EF Core cannot say, so that
        // the key is stored once.
        var check = modelBuilder.Entity<SiteCheck>();
        check.ToTable("SiteChecks");
        check.HasKey(item => new { item.Site, item.At });
        check.Property(item => item.Site).HasMaxLength(32);

        var day = modelBuilder.Entity<SiteDay>();
        day.ToTable("SiteDays");
        day.HasKey(item => new { item.Site, item.Day });
        day.Property(item => item.Site).HasMaxLength(32);

        var siteBreak = modelBuilder.Entity<SiteBreak>();
        siteBreak.ToTable("SiteBreaks");
        siteBreak.HasKey(item => new { item.Site, item.StartedAt });
        siteBreak.Property(item => item.Site).HasMaxLength(32);

        // A row for each minute in which a site was asked for, for 35 days: WITHOUT ROWID too, by the migration.
        var traffic = modelBuilder.Entity<SiteTraffic>();
        traffic.ToTable("SiteTraffic");
        traffic.HasKey(item => new { item.Site, item.Minute });
        traffic.Property(item => item.Site).HasMaxLength(32);
        traffic.Ignore(item => item.Requests);

        var trafficDay = modelBuilder.Entity<SiteTrafficDay>();
        trafficDay.ToTable("SiteTrafficDays");
        trafficDay.HasKey(item => new { item.Site, item.Day });
        trafficDay.Property(item => item.Site).HasMaxLength(32);

        var country = modelBuilder.Entity<SiteVisitCountry>();
        country.ToTable("SiteVisitCountries");
        country.HasKey(item => new { item.Site, item.Day, item.Country });
        country.Property(item => item.Site).HasMaxLength(32);
        country.Property(item => item.Country).HasMaxLength(2);

        var counted = modelBuilder.Entity<SiteCountedMinute>();
        counted.ToTable("SiteCountedMinutes");
        counted.HasKey(item => item.Minute);
        counted.Property(item => item.Minute).ValueGeneratedNever();
    }
}
