const std = @import("std");
const csv = @import("csv");
const httpz = @import("httpz");
const zts = @import("zts");

const tmpl =
    \\.page
    \\<!doctype html>
    \\<html><body>
    \\<h1>wsb-plan ok</h1>
    \\<p>csv fields={d} rows={d}</p>
    \\</body></html>
;

var g_fields: usize = 0;
var g_rows: usize = 0;

fn cbField(_: ?*anyopaque, _: usize, _: ?*anyopaque) callconv(.c) void {
    g_fields += 1;
}

fn cbRow(_: c_int, _: ?*anyopaque) callconv(.c) void {
    g_rows += 1;
}

fn index(_: *httpz.Request, res: *httpz.Response) !void {
    res.content_type = .HTML;
    try zts.print(tmpl, "page", .{ g_fields, g_rows }, res.writer());
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    var parser: csv.struct_csv_parser = undefined;
    if (csv.csv_init(&parser, 0) != 0) return error.CsvInit;
    defer csv.csv_free(&parser);

    const sample = "a,b,c\n1,2,3\n";
    _ = csv.csv_parse(&parser, sample, sample.len, cbField, cbRow, null);
    _ = csv.csv_fini(&parser, cbField, cbRow, null);

    const port: u16 = blk: {
        const s = init.environ_map.get("WSB_PLAN_PORT") orelse break :blk 8000;
        break :blk std.fmt.parseInt(u16, s, 10) catch 8000;
    };

    var server = try httpz.Server(void).init(io, gpa, .{ .address = .localhost(port) }, {});
    defer server.deinit();

    var router = try server.router(.{});
    router.get("/", index, .{});

    std.debug.print("csv fields={d} rows={d}; listening on 127.0.0.1:{d}\n", .{ g_fields, g_rows, port });
    try server.listen();
}
