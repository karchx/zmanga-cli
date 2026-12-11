const std = @import("std");
const Io = std.Io;
const cli = @import("cli");

const MangasResponse = struct { data: []Manga };
const MangaResponse = struct { data: Manga };

const Manga = struct {
    id: []const u8,
    attributes: Attributes,
    relationships: []Relationships,
};

const Attributes = struct {
    title: struct {
        en: ?[]const u8 = null,
        es: ?[]const u8 = null,
        @"ja-ro": ?[]const u8 = null,
    },
    altTitles: []struct {
        en: ?[]const u8 = null,
        es: ?[]const u8 = null,
        ja: ?[]const u8 = null,
    },
    status: ?[]const u8 = null,
};

const Relationships = struct { id: []const u8, type: []const u8, attributes: ?AttributesRelation = null };

const AttributesRelation = struct { description: []const u8, volume: ?[]const u8 = null, fileName: ?[]const u8 = null };

// CHAPTERS
const FeedResponse = struct {
    result: []const u8,
    data: []Chapter,
    limit: u32,
    offset: u32,
    total: u32,
};

const Chapter = struct {
    id: []const u8,
    attributes: ChapterAttributes,
};

const ChapterAttributes = struct {
    volume: ?[]const u8 = null,
    chapter: ?[]const u8 = null,
    title: ?[]const u8 = null,
    translatedLanguage: []const u8,
    pages: u32,
    externalUrl: ?[]const u8 = null, // Importante: algunos capítulos apuntan a sitios externos (MangaPlus) y no tienen páginas alojadas en MangaDex
};

// Manga images
const AtHomeResponse = struct {
    result: []const u8,
    baseUrl: []const u8,
    chapter: struct {
        hash: []const u8,
        data: [][]const u8,
        dataSaver: [][]const u8,
    },
};

fn print_error_and_exit(io: std.Io, err: anyerror) noreturn {
    const stderr = std.Io.File.stderr();
    switch (err) {
        cli.CliError.ShowHelp => {
            std.process.exit(0);
        },
        else => {
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "Error: {s}\n", .{@errorName(err)}) catch "Error: unknown\n";
            stderr.writeStreamingAll(io, msg) catch {};
        },
    }

    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    var gpa = std.heap.ArenaAllocator.init(init.gpa);
    defer gpa.deinit();
    const global_allocator = gpa.allocator();

    const all_args = try init.minimal.args.toSlice(global_allocator);

    const argv = if (all_args.len > 0) all_args[1..] else all_args[0..0];
    const options = cli.parse_args(global_allocator, argv) catch |err| print_error_and_exit(init.io, err);
    defer cli.free_options(global_allocator, options);

    var client: std.http.Client = .{
        .allocator = global_allocator,
        .io = init.io,
    };

    defer client.deinit();

    var body: std.Io.Writer.Allocating = .init(global_allocator);
    defer body.deinit();

    if (options.search) {
        search_manga(init.io, &client, &body, options.query, global_allocator) catch |err| print_error_and_exit(init.io, err);
    } else if (options.fetch) {
        get_characters(init.io, &client, &body, global_allocator, options.query, "es-la") catch |err| print_error_and_exit(init.io, err);
        // get_manga(&client, &body, options.query, global_allocator) catch |err| print_error_and_exit(init.io, err);
    } else if (options.open) {
        download_and_open_character(
            &client,
            &body,
            global_allocator,
            init.io,
            options.query,
        ) catch |err| print_error_and_exit(init.io, err);
    }
}

fn get_characters(
    io: Io,
    client: *std.http.Client,
    body: *Io.Writer.Allocating,
    gpa: std.mem.Allocator,
    manga_id: []const u8,
    lang: []const u8,
) !void {
    body.clearRetainingCapacity();

    const url = try std.fmt.allocPrint(gpa, "https://api.mangadex.org/manga/{s}/feed?translatedLanguage[]={s}&order[chapter]=asc&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic&includeUnavailable=1&limit=100", .{ manga_id, lang });

    defer gpa.free(url);

    const res = try client.fetch(.{
        .location = .{ .url = url },
        .method = .GET,
        .headers = .{
            .user_agent = .{ .override = "MiLectorMangaZig/0.1" },
        },
        .response_writer = &body.writer,
    });

    if (res.status != .ok) {
        std.debug.print("Error HTTP in get chapter {}\n", .{res.status});
        return error.HttpError;
    }

    const parsed = try std.json.parseFromSlice(
        FeedResponse,
        gpa,
        body.written(),
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();

    const compact = try std.json.Stringify.valueAlloc(gpa, parsed.value, .{ .whitespace = .minified, .emit_null_optional_fields = false });
    defer gpa.free(compact);

    try stdout_response(io, compact);
}

fn download_and_open_character(
    client: *std.http.Client,
    body: *Io.Writer.Allocating,
    gpa: std.mem.Allocator,
    io: Io,
    chapter_id: []const u8,
) !void {
    body.clearRetainingCapacity();

    const server_url = try std.fmt.allocPrint(gpa, "https://api.mangadex.org/at-home/server/{s}", .{chapter_id});
    defer gpa.free(server_url);

    const tmp_dir = try std.fmt.allocPrint(gpa, "/tmp/zig-manga/{s}", .{chapter_id});
    defer gpa.free(tmp_dir);

    const already_exists_tmp_dir = if (Io.Dir.cwd().access(io, tmp_dir, .{})) |_| true else |_| false;

    const cbz_path = try std.fmt.allocPrint(gpa, "/tmp/zig-manga/{s}.cbz", .{chapter_id});
    defer gpa.free(cbz_path);

    const already_exists_cbz = if (Io.Dir.cwd().access(io, cbz_path, .{})) |_| true else |_| false;

    if (already_exists_tmp_dir) {
        try send_progress(io, "Already exists chapter", .{});
    } else {
        const res = try client.fetch(.{
            .location = .{ .url = server_url },
            .method = .GET,
            .headers = .{
                .user_agent = .{ .override = "MiLectorMangaZig/0.1" },
            },
            .response_writer = &body.writer,
        });

        if (res.status != .ok) return error.ServerFechFailed;

        const parsed = try std.json.parseFromSlice(
            AtHomeResponse,
            gpa,
            body.written(),
            .{ .ignore_unknown_fields = true, .allocate = .alloc_always },
        );
        defer parsed.deinit();

        const info = parsed.value;
        Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
        try Io.Dir.cwd().createDirPath(io, tmp_dir);

        for (info.chapter.data, 1..) |filename, idx| {
            body.clearRetainingCapacity();

            const img_url = try std.fmt.allocPrint(gpa, "{s}/data/{s}/{s}", .{ info.baseUrl, info.chapter.hash, filename });
            defer gpa.free(img_url);

            try send_progress(io, "Download pages {d}/{d}...\n", .{ idx, info.chapter.data.len });

            const img_res = try client.fetch(.{
                .location = .{ .url = img_url },
                .method = .GET,
                .headers = .{
                    .user_agent = .{ .override = "MiLectorMangaZig/0.1" },
                },
                .response_writer = &body.writer,
            });

            if (img_res.status != .ok) return error.PageDownloadFailed;

            const ext = Io.Dir.path.extension(filename);
            const out_path = try std.fmt.allocPrint(gpa, "{s}/{d:0>3}{s}", .{ tmp_dir, idx, ext });

            defer gpa.free(out_path);
            const file = try Io.Dir.cwd().createFile(io, out_path, .{});
            defer file.close(io);

            var buf: [4096]u8 = undefined;
            var file_writer = file.writer(io, &buf);
            const w = &file_writer.interface;

            try w.writeAll(body.written());
            try w.flush();
            try io.sleep(.fromMilliseconds(250), .awake);
        }
    }

    if (already_exists_cbz) {
        try send_progress(io, "Already exists zip chapter", .{});
    } else {
        const pattern = try std.fmt.allocPrint(gpa, "{s}/*", .{tmp_dir});
        defer gpa.free(pattern);

        const zip_cmd = try std.fmt.allocPrint(gpa, "zip -q -j {s} {s}", .{ cbz_path, pattern });
        defer gpa.free(zip_cmd);

        var zip_proc = try std.process.spawn(io, .{
            .argv = &.{
                "sh",
                "-c",
                zip_cmd,
            },
        });
        _ = try zip_proc.wait(io);
    }

    try send_progress(io, "open Zathura...\n", .{});
    // zathura process
    _ = try std.process.spawn(io, .{
        .argv = &.{ "zathura", cbz_path, "--mode", "fullscreen" },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
}

fn get_manga(client: *std.http.Client, body: *Io.Writer.Allocating, manga_id: []const u8, gpa: std.mem.Allocator) !void {
    body.clearRetainingCapacity();

    const url = try std.fmt.allocPrint(gpa, "https://api.mangadex.org/manga/{s}?includes[]=cover_art", .{manga_id});
    defer gpa.free(url);

    _ = try client.fetch(.{
        .location = .{ .url = url },
        .method = .GET,
        .headers = .{
            .user_agent = .{ .override = "MiLectorMangaZig/0.1" },
        },
        .response_writer = &body.writer,
    });

    const parsed = try std.json.parseFromSlice(
        MangaResponse,
        gpa,
        body.written(),
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();

    const manga = parsed.value.data;

    const title = manga.attributes.title.es orelse
        manga.attributes.title.@"ja-ro" orelse
        manga.attributes.title.en orelse
        "No title";

    var altTitle: []const u8 = "";
    for (manga.attributes.altTitles) |alt| {
        altTitle = alt.es orelse alt.en orelse alt.ja orelse "Nothing";
    }

    var covert_art: []const u8 = "";
    for (manga.relationships) |relations| {
        if (std.mem.eql(u8, relations.type, "cover_art")) {
            if (relations.attributes) |attr| {
                covert_art = attr.fileName orelse "alt.jpg";
            }
        }
    }

    // {base_url_covers}/id
    const url_covers = "https://mangadex.org/covers/787bf212-8f36-4554-9591-fd0e3c03c3b7/";

    std.debug.print("Title: {s} alt title: {s}\n", .{ title, altTitle });
    std.debug.print("Covert Art: {s}{s}", .{ url_covers, covert_art });
}

fn search_manga(
    io: Io,
    client: *std.http.Client,
    body: *Io.Writer.Allocating,
    query: []const u8,
    gpa: std.mem.Allocator,
) !void {
    const url = try std.fmt.allocPrint(gpa, "https://api.mangadex.org/manga?title={s}&limit=5&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic&includes[]=cover_art&order[followedCount]=desc&order[relevance]=desc", .{query});
    defer gpa.free(url);

    _ = try client.fetch(.{
        .location = .{ .url = url },
        .method = .GET,
        .headers = .{
            .user_agent = .{ .override = "MiLectorMangaZig/0.1" },
        },
        .response_writer = &body.writer,
    });

    const parsed = try std.json.parseFromSlice(
        MangasResponse,
        gpa,
        body.written(),
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();

    const compact = try std.json.Stringify.valueAlloc(gpa, parsed.value, .{ .whitespace = .minified, .emit_null_optional_fields = false });
    defer gpa.free(compact);

    try stdout_response(io, compact);
}

fn stdout_response(io: Io, compact: []u8) !void {
    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const out = &stdout_writer.interface;

    try out.writeAll(compact);
    try out.writeByte('\n');
    try out.flush();
}

fn send_progress(io: Io, comptime fmt: []const u8, args: anytype) !void {
    var stdout_buf: [256]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const out = &stdout_writer.interface;

    try out.print(fmt ++ "\n", args);
    try out.flush();
}
