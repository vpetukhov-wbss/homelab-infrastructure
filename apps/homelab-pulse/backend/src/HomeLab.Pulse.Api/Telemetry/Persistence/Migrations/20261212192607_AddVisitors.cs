using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace HomeLab.Pulse.Api.Telemetry.Persistence.Migrations;

/// <inheritdoc />
public partial class AddVisitors : Migration
{
    /// <inheritdoc />
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.CreateTable(
            name: "OwnerAddresses",
            columns: table => new
            {
                Address = table.Column<string>(type: "TEXT", maxLength: 45, nullable: false),
                UntilUtcTicks = table.Column<long>(type: "INTEGER", nullable: false)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_OwnerAddresses", x => x.Address);
            });

        migrationBuilder.CreateTable(
            name: "Visitors",
            columns: table => new
            {
                Address = table.Column<string>(type: "TEXT", maxLength: 45, nullable: false),
                FirstSeenUtcTicks = table.Column<long>(type: "INTEGER", nullable: false),
                LastSeenUtcTicks = table.Column<long>(type: "INTEGER", nullable: false),
                Visits = table.Column<int>(type: "INTEGER", nullable: false),
                Client = table.Column<string>(type: "TEXT", maxLength: 40, nullable: false),
                IsBot = table.Column<bool>(type: "INTEGER", nullable: false)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_Visitors", x => x.Address);
            });

        migrationBuilder.CreateTable(
            name: "VisitorTotals",
            columns: table => new
            {
                Id = table.Column<int>(type: "INTEGER", nullable: false)
                    .Annotation("Sqlite:Autoincrement", true),
                Counted = table.Column<long>(type: "INTEGER", nullable: false),
                StartedUtcTicks = table.Column<long>(type: "INTEGER", nullable: false)
            },
            constraints: table =>
            {
                table.PrimaryKey("PK_VisitorTotals", x => x.Id);
            });

        migrationBuilder.InsertData(
            table: "VisitorTotals",
            columns: ["Id", "Counted", "StartedUtcTicks"],
            values: [1, 0L, 0L]);

        migrationBuilder.CreateIndex(
            name: "IX_Visitors_LastSeenUtcTicks",
            table: "Visitors",
            column: "LastSeenUtcTicks");
    }

    /// <inheritdoc />
    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.DropTable(
            name: "OwnerAddresses");

        migrationBuilder.DropTable(
            name: "Visitors");

        migrationBuilder.DropTable(
            name: "VisitorTotals");
    }
}
