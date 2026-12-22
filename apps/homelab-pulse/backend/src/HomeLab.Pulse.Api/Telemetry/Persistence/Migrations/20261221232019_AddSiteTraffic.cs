using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace HomeLab.Pulse.Api.Telemetry.Persistence.Migrations;

/// <inheritdoc />
public partial class AddSiteTraffic : Migration
{
    /// <inheritdoc />
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        // An INTEGER PRIMARY KEY is the row's own number already: the key is stored once.
        migrationBuilder.CreateTable(
            name: "SiteCountedMinutes",
            columns: table => new
            {
                Minute = table.Column<long>(type: "INTEGER", nullable: false)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_SiteCountedMinutes", x => x.Minute);
            });

        // By hand: the key is the table. EF Core cannot say WITHOUT ROWID, and would store the key twice.
        migrationBuilder.Sql("""
            CREATE TABLE "SiteTraffic" (
                "Site" TEXT NOT NULL,
                "Minute" INTEGER NOT NULL,
                "Answered" INTEGER NOT NULL,
                "Moved" INTEGER NOT NULL,
                "Missing" INTEGER NOT NULL,
                "Failed" INTEGER NOT NULL,
                "People" INTEGER NOT NULL,
                "Bots" INTEGER NOT NULL,
                "Own" INTEGER NOT NULL,
                CONSTRAINT "PK_SiteTraffic" PRIMARY KEY ("Site", "Minute")
            ) WITHOUT ROWID;
            """);

        migrationBuilder.CreateTable(
            name: "SiteTrafficDays",
            columns: table => new
            {
                Site = table.Column<string>(type: "TEXT", maxLength: 32, nullable: false),
                Day = table.Column<int>(type: "INTEGER", nullable: false),
                Requests = table.Column<int>(type: "INTEGER", nullable: false),
                People = table.Column<int>(type: "INTEGER", nullable: false),
                Bots = table.Column<int>(type: "INTEGER", nullable: false),
                Own = table.Column<int>(type: "INTEGER", nullable: false),
                BusiestRequests = table.Column<int>(type: "INTEGER", nullable: false),
                BusiestMinute = table.Column<long>(type: "INTEGER", nullable: false)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_SiteTrafficDays", x => new { x.Site, x.Day });
            });

        migrationBuilder.CreateTable(
            name: "SiteVisitCountries",
            columns: table => new
            {
                Site = table.Column<string>(type: "TEXT", maxLength: 32, nullable: false),
                Day = table.Column<int>(type: "INTEGER", nullable: false),
                Country = table.Column<string>(type: "TEXT", maxLength: 2, nullable: false),
                People = table.Column<int>(type: "INTEGER", nullable: false)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_SiteVisitCountries", x => new { x.Site, x.Day, x.Country });
            });
    }

    /// <inheritdoc />
    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.DropTable(
            name: "SiteCountedMinutes");

        migrationBuilder.DropTable(
            name: "SiteTraffic");

        migrationBuilder.DropTable(
            name: "SiteTrafficDays");

        migrationBuilder.DropTable(
            name: "SiteVisitCountries");
    }
}
