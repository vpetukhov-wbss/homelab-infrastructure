using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace HomeLab.Pulse.Api.Telemetry.Persistence.Migrations;

/// <inheritdoc />
public partial class AddSites : Migration
{
    /// <inheritdoc />
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.CreateTable(
            name: "SiteBreaks",
            columns: table => new
            {
                Site = table.Column<string>(type: "TEXT", maxLength: 32, nullable: false),
                StartedAt = table.Column<long>(type: "INTEGER", nullable: false),
                LastFailedAt = table.Column<long>(type: "INTEGER", nullable: false),
                EndedAt = table.Column<long>(type: "INTEGER", nullable: true),
                Cause = table.Column<int>(type: "INTEGER", nullable: false)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_SiteBreaks", x => new { x.Site, x.StartedAt });
            });

        // By hand: the key is the table. EF Core cannot say WITHOUT ROWID, and would store the key twice.
        migrationBuilder.Sql("""
            CREATE TABLE "SiteChecks" (
                "Site" TEXT NOT NULL,
                "At" INTEGER NOT NULL,
                "Failure" INTEGER NOT NULL,
                "Microseconds" INTEGER NULL,
                "DirectMicroseconds" INTEGER NULL,
                CONSTRAINT "PK_SiteChecks" PRIMARY KEY ("Site", "At")
            ) WITHOUT ROWID;
            """);

        migrationBuilder.CreateTable(
            name: "SiteDays",
            columns: table => new
            {
                Site = table.Column<string>(type: "TEXT", maxLength: 32, nullable: false),
                Day = table.Column<int>(type: "INTEGER", nullable: false),
                FirstAt = table.Column<long>(type: "INTEGER", nullable: false),
                Checks = table.Column<int>(type: "INTEGER", nullable: false),
                Answered = table.Column<int>(type: "INTEGER", nullable: false),
                FastestMicroseconds = table.Column<int>(type: "INTEGER", nullable: true),
                FastestAt = table.Column<long>(type: "INTEGER", nullable: true),
                SlowestMicroseconds = table.Column<int>(type: "INTEGER", nullable: true),
                SlowestAt = table.Column<long>(type: "INTEGER", nullable: true)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_SiteDays", x => new { x.Site, x.Day });
            });
    }

    /// <inheritdoc />
    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.DropTable(
            name: "SiteBreaks");

        migrationBuilder.DropTable(
            name: "SiteChecks");

        migrationBuilder.DropTable(
            name: "SiteDays");
    }
}
