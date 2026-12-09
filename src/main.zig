const std = @import("std");
const Io = std.Io;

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

// CHARACTERS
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

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var client: std.http.Client = .{
        .allocator = gpa,
        .io = init.io,
    };

    defer client.deinit();

    var body: std.Io.Writer.Allocating = .init(gpa);
    defer body.deinit();

    getCharacters(&client, &body, gpa, "67e7453b-9ee5-4ae5-9316-215b03e4a71d", "es-la") catch |err| {
        std.debug.print("Error {}\n", .{err});
    };
    // getCharacters(&client, &body, gpa, "a3d8d4b6-5365-4994-b0b2-e76ffaded8cf", "es-la") catch |err| {
    //     std.debug.print("Error {}\n", .{err});
    // };

    var input_buf: [128]u8 = undefined;
    const chapter_id = try getChapterIdPromp(init.io, &input_buf);

    try downloadAndOpenCharacter(
        &client,
        &body,
        gpa,
        init.io,
        chapter_id,
    );

    // getManga(&client, &body, gpa) catch {
    //     std.debug.print("Error get mangs", .{});
    // };
}

fn getCharacters(client: *std.http.Client, body: *Io.Writer.Allocating, gpa: std.mem.Allocator, manga_id: []const u8, lang: []const u8) !void {
    body.clearRetainingCapacity();

    const url = try std.fmt.allocPrint(gpa, "https://api.mangadex.org/manga/{s}/feed?translatedLanguage[]={s}&order[chapter]=asc&limit=100", .{ manga_id, lang });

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

    std.debug.print("\n--- Found Chapters ({d} de {d}) ---\n", .{
        parsed.value.data.len,
        parsed.value.total,
    });

    for (parsed.value.data) |cap| {
        if (cap.attributes.externalUrl != null) continue;

        const num = cap.attributes.chapter orelse "Oneshot";
        const title = cap.attributes.title orelse "No title";
        const volume = cap.attributes.volume orelse "Oneshot";
        std.debug.print("Volume: {s} Cap.{s}: {s} [{d} pag.] (ID:{s})\n", .{ volume, num, title, cap.attributes.pages, cap.id });
    }
}

fn downloadAndOpenCharacter(
    client: *std.http.Client,
    body: *Io.Writer.Allocating,
    gpa: std.mem.Allocator,
    io: Io,
    chapter_id: []const u8,
) !void {
    body.clearRetainingCapacity();

    const server_url = try std.fmt.allocPrint(gpa, "https://api.mangadex.org/at-home/server/{s}", .{chapter_id});
    defer gpa.free(server_url);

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

    const tmp_dir = try std.fmt.allocPrint(gpa, "/tmp/zig-manga/{s}", .{chapter_id});
    defer gpa.free(tmp_dir);

    const already_exists_tmp_dir = if (Io.Dir.cwd().access(io, tmp_dir, .{})) |_| true else |_| false;

    const cbz_path = try std.fmt.allocPrint(gpa, "/tmp/zig-manga/{s}.cbz", .{chapter_id});
    defer gpa.free(cbz_path);

    const already_exists_cbz = if (Io.Dir.cwd().access(io, cbz_path, .{})) |_| true else |_| false;

    if (already_exists_tmp_dir) {
        std.log.info("Already exists chapter", .{});
    } else {
        Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
        try Io.Dir.cwd().createDirPath(io, tmp_dir);

        for (info.chapter.data, 1..) |filename, idx| {
            body.clearRetainingCapacity();

            const img_url = try std.fmt.allocPrint(gpa, "{s}/data/{s}/{s}", .{ info.baseUrl, info.chapter.hash, filename });
            defer gpa.free(img_url);

            std.debug.print("Download pages {d}/{d}...\n", .{ idx, info.chapter.data.len });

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
        std.log.info("Already exists zip chapter", .{});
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

    std.debug.print("open Zathura...\n", .{});
    // zathura process
    _ = try std.process.spawn(io, .{
        .argv = &.{ "zathura", cbz_path, "--mode", "fullscreen" },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
}

fn getManga(client: *std.http.Client, body: *Io.Writer.Allocating, gpa: std.mem.Allocator) !void {
    body.clearRetainingCapacity();
    const url = "https://api.mangadex.org/manga/a3d8d4b6-5365-4994-b0b2-e76ffaded8cf?includes[]=cover_art";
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
    const url_covers = "https://mangadex.org/covers/a3d8d4b6-5365-4994-b0b2-e76ffaded8cf/";

    std.debug.print("Title: {s} alt title: {s}\n", .{ title, altTitle });
    std.debug.print("Covert Art: {s}{s}", .{ url_covers, covert_art });
}

fn get_mangas(client: *std.http.Client, body: *Io.Writer.Allocating, gpa: std.mem.Allocator) !void {
    const url = "https://api.mangadex.org/manga?title=atelier&availableTranslatedLanguage[]=es&availableTranslatedLanguage[]=es-la&limit=5";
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

    for (parsed.value.data) |manga| {
        const title = manga.attributes.title.es orelse
            manga.attributes.title.@"ja-ro" orelse
            manga.attributes.title.en orelse
            "No title";

        var altTitle: []const u8 = "Nothing";
        for (manga.attributes.altTitles) |alt| {
            altTitle = alt.es orelse alt.en orelse alt.ja orelse "Nothing";
        }

        std.debug.print("ID: {s} | Title: {s} - Sub title: {s}\n", .{ manga.id, title, altTitle });
    }
}

fn getChapterIdPromp(io: Io, buf: []u8) ![]const u8 {
    std.debug.print("\nEnter chapter ID for read: ", .{});

    var stdin_reader = Io.File.stdin().reader(io, buf);
    const line = try stdin_reader.interface.takeDelimiterInclusive('\n');
    return std.mem.trim(u8, line, "\r\n\t");
}
