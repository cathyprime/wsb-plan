const std = @import("std");
const csv = @import("csv");
const httpz = @import("httpz");
const zts = @import("zts");

pub fn main() !void {
    var parser: csv.struct_csv_parser = undefined;
    if (csv.csv_init(&parser, 0) != 0) return error.CsvInit;
    defer csv.csv_free(&parser);

    _ = httpz;
    _ = zts;

    std.debug.print("toolchain ok\n", .{});
}
