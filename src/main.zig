const std = @import("std");
const csv = @import("csv");
const httpz = @import("httpz");
const zts = @import("zts");

const Io = std.Io;
const Allocator = std.mem.Allocator;

const tmpl = @embedFile("page.zts.html");

var page_rw: Io.RwLock = .init;
var PAGE: []const u8 = "";
var PAGE_DAY: i64 = 0;
var PAGE_COUNT: usize = 0;

var g_gpa: Allocator = undefined;
var g_io: Io = undefined;
var g_dir: []const u8 = "";

fn currentDay() i64 {
    const ts = Io.Timestamp.now(g_io, .real);
    const secs: i64 = @intCast(@divFloor(ts.nanoseconds, 1_000_000_000));
    return @divFloor(secs, 86400);
}

// Re-reads the CSVs and re-renders PAGE for `day`. Caller must hold page_rw exclusively.
fn regen(day: i64) !void {
    var scratch = std.heap.ArenaAllocator.init(g_gpa);
    defer scratch.deinit();
    const a = scratch.allocator();

    const lessons = try loadLessons(a, g_io, g_dir);
    std.sort.pdq(Lesson, lessons, {}, lessThan);
    const rendered = try renderPage(a, lessons, day);

    const page = try g_gpa.dupe(u8, rendered);
    if (PAGE.len > 0) g_gpa.free(PAGE);
    PAGE = page;
    PAGE_COUNT = lessons.len;
    PAGE_DAY = day;
}

const weekday_abbr = [_][]const u8{
    "Niedziela",
    "Poniedziałek",
    "Wtorek",
    "Środa",
    "Czwartek",
    "Piątek",
    "Sobota"
};
const month_abbr = [_][]const u8{
    "Sty.",
    "Lut.",
    "Mar.",
    "Kwi.",
    "Maj",
    "Cze.",
    "Lip.",
    "Sie.",
    "Wrz.",
    "Paź.",
    "Lis.",
    "Gru."
};

const Lesson = struct {
    date: []const u8 = "",
    start: []const u8 = "",
    stop: []const u8 = "",
    room: []const u8 = "",
    subject: []const u8 = "",
    form: []const u8 = "",
    subform: []const u8 = "",
    group: []const u8 = "",
    teacher: []const u8 = "",
    link: []const u8 = "",
};

const Builder = struct {
    a: Allocator,
    rows: std.ArrayList([][]const u8) = .empty,
    fields: std.ArrayList([]const u8) = .empty,
    oom: bool = false,
};

fn fieldCb(buf: ?*anyopaque, len: usize, data: ?*anyopaque) callconv(.c) void {
    const b: *Builder = @ptrCast(@alignCast(data.?));
    const src: []const u8 = if (len == 0) "" else @as([*]const u8, @ptrCast(buf.?))[0..len];
    const copy = b.a.dupe(u8, src) catch {
        b.oom = true;
        return;
    };
    b.fields.append(b.a, copy) catch {
        b.oom = true;
    };
}

fn rowCb(_: c_int, data: ?*anyopaque) callconv(.c) void {
    const b: *Builder = @ptrCast(@alignCast(data.?));
    const row = b.fields.toOwnedSlice(b.a) catch {
        b.oom = true;
        return;
    };
    b.rows.append(b.a, row) catch {
        b.oom = true;
    };
}

fn daysFromCivil(y_in: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) y_in - 1 else y_in;
    const era = @divFloor(if (y >= 0) y else y - 399, 400);
    const yoe = y - era * 400;
    const doy = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

fn weekdayFromDays(z: i64) usize {
    const w = @mod(z + 4, 7);
    return @intCast(w);
}

const Date = struct { y: i64, m: i64, d: i64 };

fn parseDate(s: []const u8) ?Date {
    if (s.len < 10) return null;
    const y = std.fmt.parseInt(i64, s[0..4], 10) catch return null;
    const m = std.fmt.parseInt(i64, s[5..7], 10) catch return null;
    const d = std.fmt.parseInt(i64, s[8..10], 10) catch return null;
    return .{ .y = y, .m = m, .d = d };
}

fn formatHeading(a: Allocator, date: []const u8) ![]const u8 {
    const dt = parseDate(date) orelse return a.dupe(u8, date);
    const wd = weekdayFromDays(daysFromCivil(dt.y, dt.m, dt.d));
    const mon = month_abbr[@intCast(dt.m - 1)];
    return std.fmt.allocPrint(a, "{s}, {d} {s} {d}", .{ weekday_abbr[wd], dt.d, mon, dt.y });
}

fn findCol(header: []const []const u8, name: []const u8) ?usize {
    for (header, 0..) |h, i| {
        if (std.mem.eql(u8, h, name)) return i;
    }
    return null;
}

fn cell(row: []const []const u8, idx: ?usize) []const u8 {
    const i = idx orelse return "";
    if (i >= row.len) return "";
    return row[i];
}

var highlight_groups: []const []const u8 = &.{};

fn isMine(group: []const u8) bool {
    if (highlight_groups.len == 0) return false;
    var it = std.mem.splitScalar(u8, group, ',');
    while (it.next()) |tok| {
        const t = std.mem.trim(u8, tok, " ");
        for (highlight_groups) |g| {
            if (std.mem.eql(u8, t, g)) return true;
        }
    }
    return false;
}

fn groupRank(l: Lesson) u8 {
    return if (isMine(l.group)) 0 else 1;
}

fn lessThan(_: void, a: Lesson, b: Lesson) bool {
    const dc = std.mem.order(u8, a.date, b.date);
    if (dc != .eq) return dc == .lt;

    const ra = groupRank(a);
    const rb = groupRank(b);
    if (ra != rb) return ra < rb;

    const gc = std.mem.order(u8, a.group, b.group);
    if (gc != .eq) return gc == .lt;

    return std.mem.order(u8, a.start, b.start) == .lt;
}

fn loadLessons(a: Allocator, io: Io, dir_path: []const u8) ![]Lesson {
    var all: std.ArrayList(Lesson) = .empty;
    var dir = Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return &.{};
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".csv")) continue;
        const bytes = dir.readFileAlloc(io, entry.name, a, .limited(8 * 1024 * 1024)) catch continue;
        const part = buildLessons(a, bytes) catch continue;
        try all.appendSlice(a, part);
    }
    return all.toOwnedSlice(a);
}

fn buildLessons(a: Allocator, bytes: []const u8) ![]Lesson {
    var b = Builder{ .a = a };
    var parser: csv.struct_csv_parser = undefined;
    if (csv.csv_init(&parser, 0) != 0) return error.CsvInit;
    defer csv.csv_free(&parser);
    _ = csv.csv_parse(&parser, bytes.ptr, bytes.len, fieldCb, rowCb, &b);
    _ = csv.csv_fini(&parser, fieldCb, rowCb, &b);
    if (b.oom) return error.OutOfMemory;

    if (b.rows.items.len < 2) return &.{};
    const header = b.rows.items[0];

    const i_date = findCol(header, "Data");
    const i_start = findCol(header, "Godzina rozpoczęcia");
    const i_stop = findCol(header, "Godzina zakończenia");
    const i_room = findCol(header, "Sale");
    const i_subject = findCol(header, "Przedmiot");
    const i_form = findCol(header, "Forma zajęć");
    const i_subform = findCol(header, "Podforma zajęć");
    const i_group = findCol(header, "Nazwy grup");
    const i_first = findCol(header, "Imię");
    const i_last = findCol(header, "Nazwisko");
    const i_link = findCol(header, "Link do spotkania online");

    var list: std.ArrayList(Lesson) = .empty;
    for (b.rows.items[1..]) |row| {
        const first = cell(row, i_first);
        const last = cell(row, i_last);
        const teacher = std.mem.trim(u8, try std.fmt.allocPrint(a, "{s} {s}", .{ first, last }), " ");
        try list.append(a, .{
            .date = cell(row, i_date),
            .start = cell(row, i_start),
            .stop = cell(row, i_stop),
            .room = cell(row, i_room),
            .subject = cell(row, i_subject),
            .form = cell(row, i_form),
            .subform = cell(row, i_subform),
            .group = cell(row, i_group),
            .teacher = teacher,
            .link = cell(row, i_link),
        });
    }
    return list.toOwnedSlice(a);
}

fn renderLesson(a: Allocator, w: *Io.Writer, l: Lesson) !void {
    const room = if (l.room.len > 0) l.room else if (l.link.len > 0) "online" else "";
    const link_html = if (l.link.len > 0)
        try std.fmt.allocPrint(a, "<a href=\"{s}\">meeting</a>", .{l.link})
    else
        "";
    const chars = std.unicode.utf8CountCodepoints(l.subject) catch l.subject.len;
    const gchars = std.unicode.utf8CountCodepoints(l.group) catch l.group.len;
    const hl: []const u8 = if (isMine(l.group)) " mine" else "";
    try zts.print(tmpl, "lesson", .{
        .hl = hl,
        .start = l.start,
        .stop = l.stop,
        .subject = l.subject,
        .chars = chars,
        .room = room,
        .teacher = l.teacher,
        .form = l.form,
        .subform = l.subform,
        .group = l.group,
        .gchars = gchars,
        .link = link_html,
    }, w);
}

fn renderPage(a: Allocator, lessons: []Lesson, today: i64) ![]const u8 {
    var aw: Io.Writer.Allocating = .init(a);
    const w = &aw.writer;

    try zts.write(tmpl, "head", w);

    var any = false;
    var cur_date: []const u8 = "";
    for (lessons) |l| {
        const dt = parseDate(l.date) orelse continue;
        if (daysFromCivil(dt.y, dt.m, dt.d) < today) continue;
        any = true;
        if (!std.mem.eql(u8, l.date, cur_date)) {
            if (cur_date.len > 0) try zts.write(tmpl, "day_close", w);
            cur_date = l.date;
            try zts.print(tmpl, "day_open", .{ .heading = try formatHeading(a, l.date) }, w);
        }
        try renderLesson(a, w, l);
    }
    if (cur_date.len > 0) try zts.write(tmpl, "day_close", w);
    if (!any) try zts.write(tmpl, "empty", w);

    try zts.write(tmpl, "foot", w);
    return aw.toOwnedSlice();
}

fn index(_: *httpz.Request, res: *httpz.Response) !void {
    const today = currentDay();

    page_rw.lockSharedUncancelable(g_io);
    if (today <= PAGE_DAY) {
        defer page_rw.unlockShared(g_io);
        res.content_type = .HTML;
        res.body = try res.arena.dupe(u8, PAGE);
        return;
    }
    page_rw.unlockShared(g_io);

    page_rw.lockUncancelable(g_io);
    defer page_rw.unlock(g_io);
    if (today > PAGE_DAY) regen(today) catch {};

    res.content_type = .HTML;
    res.body = try res.arena.dupe(u8, PAGE);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.arena.allocator();

    const dir_path = init.environ_map.get("WSB_PLAN_DATA_DIR") orelse "/tmp/wsb_plan";
    const port: u16 = blk: {
        const s = init.environ_map.get("WSB_PLAN_PORT") orelse break :blk 8000;
        break :blk std.fmt.parseInt(u16, s, 10) catch 8000;
    };

    if (init.environ_map.get("WSB_PLAN_GROUPS")) |raw| {
        var groups: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, raw, ',');
        while (it.next()) |tok| {
            const t = std.mem.trim(u8, tok, " ");
            if (t.len == 0) continue;
            try groups.append(a, t);
        }
        highlight_groups = try groups.toOwnedSlice(a);
    }

    g_gpa = init.gpa;
    g_io = io;
    g_dir = dir_path;

    try regen(currentDay());

    var server = try httpz.Server(void).init(io, init.gpa, .{ .address = .localhost(port) }, {});
    defer server.deinit();
    var router = try server.router(.{});
    router.get("/", index, .{});

    var log_buf: [256]u8 = undefined;
    var stderr: Io.File.Writer = .init(.stderr(), io, &log_buf);
    const log = &stderr.interface;
    try log.print(
        "loaded {d} lessons; serving on http://127.0.0.1:{d}/\n",
        .{ PAGE_COUNT, port },
    );
    try log.flush();

    try server.listen();
}
