const std = @import("std");
const mem = std.mem;

/// Compatibility shim: ArrayList with embedded allocator (old API style).
fn ArrayList(comptime T: type) type {
    return std.array_list.Managed(T);
}

pub const CliError = error{ InvalidFlag, MissingQuerySearch, ShowHelp };

pub const CliOptions = struct {
    query: []const u8,
    search: bool,
    fetch: bool,
    open: bool,
};

pub fn free_options(allocator: mem.Allocator, options: CliOptions) void {
    allocator.free(options.query);
}

pub fn parse_args(allocator: mem.Allocator, argv: []const []const u8) !CliOptions {
    if (argv.len == 0) {
        return CliError.ShowHelp;
    }

    var query: ?[]const u8 = null;
    var search = false;
    var fetch = false;
    var open = false;

    var program_args = ArrayList([]const u8).init(allocator);

    errdefer {
        for (program_args.items) |p| allocator.free(p);
        program_args.deinit();
    }

    var i: usize = 0;
    while (i < argv.len) {
        const arg = argv[i];
        i += 1;
        if (mem.eql(u8, arg, "--")) {
            while (i < argv.len) {
                try program_args.append(try allocator.dupe(u8, argv[i]));
                i += 1;
            }
            break;
        }

        if (mem.eql(u8, arg, "search")) {
            search = true;
            query = next_flag(&i, argv, "-query", allocator) catch |err| return err;
        } else if (mem.eql(u8, arg, "fetch")) {
            fetch = true;
            query = next_flag(&i, argv, "-query", allocator) catch |err| return err;
        } else if (mem.eql(u8, arg, "open")) {
            open = true;
            query = next_flag(&i, argv, "-ch-id", allocator) catch |err| return err;
        } else {
            return CliError.InvalidFlag;
        }
    }
    const query_value = query orelse {
        return CliError.MissingQuerySearch;
    };

    return CliOptions{
        .query = query_value,
        .search = search,
        .fetch = fetch,
        .open = open,
    };
}

fn next_flag(i: *usize, argv: []const []const u8, eq_flag: []const u8, allocator: mem.Allocator) !?[]const u8 {
    var query: ?[]const u8 = null;
    const flag = argv[i.*];
    i.* += 1;

    if (mem.eql(u8, flag, eq_flag)) {
        if (i.* >= argv.len) return CliError.MissingQuerySearch;
        const search_query = argv[i.*];
        i.* += 1;
        query = try allocator.dupe(u8, search_query);
    }

    return query;
}
