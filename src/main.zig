//! `zigrok`: command line client for [zrok](https://zrok.io), built on the
//! [`zrok-zig`](https://github.com/reavermodels/zrok-zig-sdk) SDK.

const std = @import("std");
const zrok = @import("zrok");
const Io = std.Io;

const version_string = "zigrok 0.1.0";

/// Details of the last usage problem, set right before returning
/// `error.Usage`; single-threaded by construction (a CLI).
var usage_error: ?[]const u8 = null;

fn fail(message: []const u8) error{Usage} {
    usage_error = message;
    return error.Usage;
}

/// Context threaded through every command handler.
const Context = struct {
    allocator: std.mem.Allocator,
    io: Io,
    client: *zrok.ZrokClient,
    stdout: *Io.Writer,
    stderr: *Io.Writer,
};

/// Sequential argument cursor with helpers for the flag conventions.
const Args = struct {
    items: []const []const u8,
    i: usize = 0,

    fn next(self: *Args) ?[]const u8 {
        if (self.i >= self.items.len) return null;
        const arg = self.items[self.i];
        self.i += 1;
        return arg;
    }

    fn peek(self: *const Args) ?[]const u8 {
        if (self.i >= self.items.len) return null;
        return self.items[self.i];
    }

    fn rest(self: *const Args) []const []const u8 {
        return self.items[@min(self.i, self.items.len)..];
    }

    fn isFlag(arg: []const u8) bool {
        return arg.len > 2 and arg[0] == '-' and arg[1] == '-';
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;

    var stdout_buffer: [32 * 1024]u8 = undefined;
    var stdout_file: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout = &stdout_file.interface;

    var stderr_buffer: [8 * 1024]u8 = undefined;
    var stderr_file: Io.File.Writer = .init(.stderr(), io, &stderr_buffer);
    const stderr = &stderr_file.interface;

    const args = try init.minimal.args.toSlice(arena);

    if (args.len < 2) {
        printUsage(stderr) catch {};
        stderr.flush() catch {};
        std.process.exit(1);
    }

    // ------------------------------------------------------------------
    // global options
    // ------------------------------------------------------------------
    var api: ?[]const u8 = null;
    var token: ?[]const u8 = null;
    var index: usize = 1;
    while (index < args.len) {
        const arg = args[index];
        if (!Args.isFlag(arg)) break;
        if (std.mem.eql(u8, arg, "--api")) {
            if (index + 1 >= args.len) {
                usage_error = "--api requires a value";
                printError(stderr, error.Usage) catch {};
                stderr.flush() catch {};
                std.process.exit(1);
            }
            api = args[index + 1];
            index += 2;
        } else if (std.mem.eql(u8, arg, "--token")) {
            if (index + 1 >= args.len) {
                usage_error = "--token requires a value";
                printError(stderr, error.Usage) catch {};
                stderr.flush() catch {};
                std.process.exit(1);
            }
            token = args[index + 1];
            index += 2;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            printUsage(stdout) catch {};
            stdout.flush() catch {};
            stderr.flush() catch {};
            return;
        } else if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-V")) {
            stdout.print("{s}\n", .{version_string}) catch {};
            stdout.flush() catch {};
            stderr.flush() catch {};
            return;
        } else {
            usage_error = std.fmt.allocPrint(arena, "unknown option '{s}'", .{arg}) catch "unknown option";
            printError(stderr, error.Usage) catch {};
            stderr.flush() catch {};
            std.process.exit(1);
        }
    }
    if (index >= args.len) {
        printUsage(stderr) catch {};
        stderr.flush() catch {};
        std.process.exit(1);
    }
    const command = args[index];
    const command_args = args[index + 1 ..];

    // ------------------------------------------------------------------
    // client
    // ------------------------------------------------------------------
    const endpoint = api orelse
        init.environ_map.get(zrok.ENDPOINT_ENV) orelse
        init.environ_map.get(zrok.ENDPOINT_ENV_LEGACY) orelse
        zrok.DEFAULT_ENDPOINT;
    const env_token = blk: {
        const raw = init.environ_map.get(zrok.TOKEN_ENV) orelse break :blk null;
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        break :blk if (trimmed.len != 0) trimmed else null;
    };

    var client = zrok.ZrokClient.init(arena, io, endpoint) catch |err| {
        printErrorWith(stderr, err, null) catch {};
        stderr.flush() catch {};
        std.process.exit(1);
    };
    defer client.deinit();
    if (token orelse env_token) |chosen| {
        client.setToken(chosen) catch {};
    }

    var ctx = Context{
        .allocator = arena,
        .io = io,
        .client = &client,
        .stdout = stdout,
        .stderr = stderr,
    };

    run(&ctx, command, command_args) catch |err| {
        stdout.flush() catch {};
        printErrorWith(stderr, err, &client) catch {};
        stderr.flush() catch {};
        std.process.exit(1);
    };
    stdout.flush() catch {};
    stderr.flush() catch {};
}

// --------------------------------------------------------------------
// dispatch
// --------------------------------------------------------------------

fn run(ctx: *Context, command: []const u8, args: []const []const u8) !void {
    if (std.mem.eql(u8, command, "version")) {
        var value = try ctx.client.metadata().versionInventory(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, command, "configuration")) {
        var value = try ctx.client.metadata().configuration(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, command, "overview")) {
        try requireToken(ctx);
        var value = try ctx.client.metadata().overview(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, command, "account")) return runAccount(ctx, args);
    if (std.mem.eql(u8, command, "env")) return runEnv(ctx, args);
    if (std.mem.eql(u8, command, "share")) return runShare(ctx, args);
    if (std.mem.eql(u8, command, "access")) return runAccess(ctx, args);
    if (std.mem.eql(u8, command, "agent")) return runAgent(ctx, args);
    if (std.mem.eql(u8, command, "admin")) return runAdmin(ctx, args);
    if (std.mem.eql(u8, command, "metrics")) return runMetrics(ctx, args);
    return fail(std.fmt.allocPrint(ctx.allocator, "unknown command '{s}'", .{command}) catch "unknown command");
}

// --------------------------------------------------------------------
// account
// --------------------------------------------------------------------

fn runAccount(ctx: *Context, args: []const []const u8) !void {
    var parsed = Args{ .items = args };
    const sub = parsed.next() orelse
        return fail("account requires a subcommand: invite, verify, login");
    if (std.mem.eql(u8, sub, "invite")) {
        var email: ?[]const u8 = null;
        var invite_token: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--invite-token")) {
                invite_token = try flagValue(ctx, &parsed, arg);
            } else if (email == null) {
                email = arg;
            } else return fail("unexpected extra argument");
        }
        try ctx.client.account().invite(ctx.allocator, .{
            .email = email orelse return fail("account invite requires <email>"),
            .inviteToken = invite_token,
        });
        return ctx.stdout.print("invitation created\n", .{});
    }
    if (std.mem.eql(u8, sub, "verify")) {
        const register_token = parsed.next() orelse
            return fail("account verify requires <register_token>");
        var value = try ctx.client.account().verify(ctx.allocator, register_token);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "login")) {
        var email: ?[]const u8 = null;
        var password: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--password") or std.mem.eql(u8, arg, "-p")) {
                password = try flagValue(ctx, &parsed, arg);
            } else if (email == null) {
                email = arg;
            } else return fail("unexpected extra argument");
        }
        if (password == null) password = try promptPassword(ctx);
        var value = try ctx.client.account().login(ctx.allocator, .{
            .email = email orelse return fail("account login requires <email>"),
            .password = password.?,
        });
        defer value.deinit();
        return ctx.stdout.print("{s}\n", .{value.value});
    }
    return fail(std.fmt.allocPrint(ctx.allocator, "unknown account subcommand '{s}'", .{sub}) catch "unknown account subcommand");
}

// --------------------------------------------------------------------
// env
// --------------------------------------------------------------------

fn runEnv(ctx: *Context, args: []const []const u8) !void {
    try requireToken(ctx);
    var parsed = Args{ .items = args };
    const sub = parsed.next() orelse
        return fail("env requires a subcommand: enable, disable");
    if (std.mem.eql(u8, sub, "enable")) {
        var description: ?[]const u8 = null;
        var host: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--description")) {
                description = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--host")) {
                host = try flagValue(ctx, &parsed, arg);
            } else return fail(std.fmt.allocPrint(ctx.allocator, "unknown option '{s}'", .{arg}) catch "unknown option");
        }
        var value = try ctx.client.environment().enable(ctx.allocator, .{
            .description = description,
            .host = host,
        });
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "disable")) {
        const env_zid = parsed.next() orelse
            return fail("env disable requires <env_zid>");
        try ctx.client.environment().disable(ctx.allocator, env_zid);
        return ctx.stdout.print("environment disabled\n", .{});
    }
    return fail(std.fmt.allocPrint(ctx.allocator, "unknown env subcommand '{s}'", .{sub}) catch "unknown env subcommand");
}

// --------------------------------------------------------------------
// share
// --------------------------------------------------------------------

fn runShare(ctx: *Context, args: []const []const u8) !void {
    try requireToken(ctx);
    var parsed = Args{ .items = args };
    const sub = parsed.next() orelse
        return fail("share requires a subcommand: list, get, create, update, delete, names, namespaces, create-name");

    if (std.mem.eql(u8, sub, "list")) {
        var env_zid: ?[]const u8 = null;
        var share_mode: ?[]const u8 = null;
        var backend_mode: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--env-zid")) {
                env_zid = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--share-mode")) {
                share_mode = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--backend-mode")) {
                backend_mode = try flagValue(ctx, &parsed, arg);
            } else return fail(std.fmt.allocPrint(ctx.allocator, "unknown option '{s}'", .{arg}) catch "unknown option");
        }
        var value = try ctx.client.metadata().listShares(ctx.allocator, .{
            .envZId = env_zid,
            .shareMode = share_mode,
            .backendMode = backend_mode,
        });
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "get")) {
        const share_token = parsed.next() orelse
            return fail("share get requires <share_token>");
        var value = try ctx.client.metadata().getShareDetail(ctx.allocator, share_token);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "create")) {
        var env_zid: ?[]const u8 = null;
        var share_mode: ?[]const u8 = null;
        var backend_mode: ?[]const u8 = null;
        var target: ?[]const u8 = null;
        var names: std.ArrayList([]const u8) = .empty;
        var basic_auth: std.ArrayList([]const u8) = .empty;
        var oauth_provider: ?[]const u8 = null;
        var oauth_email_domains: std.ArrayList([]const u8) = .empty;
        var oauth_refresh_interval: ?[]const u8 = null;
        var access_grants: std.ArrayList([]const u8) = .empty;
        var open = false;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--env-zid")) {
                env_zid = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--share-mode")) {
                share_mode = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--backend-mode")) {
                backend_mode = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--target")) {
                target = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--name")) {
                try names.append(ctx.allocator, try flagValue(ctx, &parsed, arg));
            } else if (std.mem.eql(u8, arg, "--basic-auth")) {
                try basic_auth.append(ctx.allocator, try flagValue(ctx, &parsed, arg));
            } else if (std.mem.eql(u8, arg, "--oauth-provider")) {
                oauth_provider = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--oauth-email-domain")) {
                try oauth_email_domains.append(ctx.allocator, try flagValue(ctx, &parsed, arg));
            } else if (std.mem.eql(u8, arg, "--oauth-refresh-interval")) {
                oauth_refresh_interval = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--access-grant")) {
                try access_grants.append(ctx.allocator, try flagValue(ctx, &parsed, arg));
            } else if (std.mem.eql(u8, arg, "--open")) {
                open = true;
            } else return fail(std.fmt.allocPrint(ctx.allocator, "unknown option '{s}'", .{arg}) catch "unknown option");
        }

        const chosen_share_mode = zrok.ShareMode.parse(share_mode orelse
            return fail("--share-mode is required (public or private)") catch unreachable) orelse
            return fail(std.fmt.allocPrint(ctx.allocator, "unknown share mode '{s}'", .{share_mode.?}) catch "unknown share mode");
        const chosen_backend_mode = zrok.BackendMode.parse(backend_mode orelse
            return fail("--backend-mode is required (proxy, web, tcpTunnel, udpTunnel, caddy, drive, socks)") catch unreachable) orelse
            return fail(std.fmt.allocPrint(ctx.allocator, "unknown backend mode '{s}'", .{backend_mode.?}) catch "unknown backend mode");

        var request = zrok.ShareRequest.init(
            env_zid orelse return fail("--env-zid is required"),
            chosen_share_mode,
            chosen_backend_mode,
            target orelse return fail("--target is required"),
        );
        if (names.items.len != 0) {
            var selections: std.ArrayList(zrok.NameSelection) = .empty;
            defer selections.deinit(ctx.allocator);
            for (names.items) |value| {
                const sep = std.mem.indexOfScalar(u8, value, ':') orelse
                    return fail(std.fmt.allocPrint(ctx.allocator, "expected NAMESPACE_TOKEN:NAME, got '{s}'", .{value}) catch "bad --name");
                try selections.append(ctx.allocator, .{
                    .namespaceToken = value[0..sep],
                    .name = value[sep + 1 ..],
                });
            }
            request.nameSelections = selections.items;
        }
        if (basic_auth.items.len != 0) {
            var users: std.ArrayList(zrok.AuthUser) = .empty;
            defer users.deinit(ctx.allocator);
            for (basic_auth.items) |value| {
                const sep = std.mem.indexOfScalar(u8, value, ':') orelse
                    return fail(std.fmt.allocPrint(ctx.allocator, "expected USER:PASSWORD, got '{s}'", .{value}) catch "bad --basic-auth");
                try users.append(ctx.allocator, .{
                    .username = value[0..sep],
                    .password = value[sep + 1 ..],
                });
            }
            request = request.withBasicAuth(users.items);
        }
        if (oauth_provider) |provider| {
            const domains: ?[]const []const u8 = if (oauth_email_domains.items.len != 0)
                oauth_email_domains.items
            else
                null;
            request = request.withOauth(provider, domains, oauth_refresh_interval);
        }
        if (access_grants.items.len != 0) {
            request = request.withAccessGrants(access_grants.items);
        }
        if (open) {
            request = request.withOpenPermission();
        }

        var value = try ctx.client.share().share(ctx.allocator, request);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "update")) {
        const share_token = parsed.next() orelse
            return fail("share update requires <share_token>");
        var add_grant: std.ArrayList([]const u8) = .empty;
        var remove_grant: std.ArrayList([]const u8) = .empty;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--add-grant")) {
                try add_grant.append(ctx.allocator, try flagValue(ctx, &parsed, arg));
            } else if (std.mem.eql(u8, arg, "--remove-grant")) {
                try remove_grant.append(ctx.allocator, try flagValue(ctx, &parsed, arg));
            } else return fail(std.fmt.allocPrint(ctx.allocator, "unknown option '{s}'", .{arg}) catch "unknown option");
        }
        try ctx.client.share().updateShare(ctx.allocator, .{
            .shareToken = share_token,
            .addAccessGrants = if (add_grant.items.len != 0) add_grant.items else null,
            .removeAccessGrants = if (remove_grant.items.len != 0) remove_grant.items else null,
        });
        return ctx.stdout.print("share updated\n", .{});
    }
    if (std.mem.eql(u8, sub, "delete")) {
        var env_zid: ?[]const u8 = null;
        var share_token: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--env-zid")) {
                env_zid = try flagValue(ctx, &parsed, arg);
            } else if (share_token == null) {
                share_token = arg;
            } else return fail("unexpected extra argument");
        }
        try ctx.client.share().unshare(ctx.allocator, .{
            .envZId = env_zid orelse return fail("--env-zid is required"),
            .shareToken = share_token orelse return fail("share delete requires <share_token>"),
        });
        return ctx.stdout.print("share deleted\n", .{});
    }
    if (std.mem.eql(u8, sub, "names")) {
        var value = try ctx.client.share().listAllNames(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "namespaces")) {
        var value = try ctx.client.share().listShareNamespaces(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "create-name")) {
        const namespace_token = parsed.next() orelse
            return fail("share create-name requires <namespace_token>");
        const name = parsed.next() orelse
            return fail("share create-name requires <name>");
        try ctx.client.share().createShareName(ctx.allocator, .{
            .namespaceToken = namespace_token,
            .name = name,
        });
        return ctx.stdout.print("name created\n", .{});
    }
    return fail(std.fmt.allocPrint(ctx.allocator, "unknown share subcommand '{s}'", .{sub}) catch "unknown share subcommand");
}

// --------------------------------------------------------------------
// access
// --------------------------------------------------------------------

fn runAccess(ctx: *Context, args: []const []const u8) !void {
    try requireToken(ctx);
    var parsed = Args{ .items = args };
    const sub = parsed.next() orelse
        return fail("access requires a subcommand: list, create, delete");

    if (std.mem.eql(u8, sub, "list")) {
        var env_zid: ?[]const u8 = null;
        var share_token: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--env-zid")) {
                env_zid = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--share-token")) {
                share_token = try flagValue(ctx, &parsed, arg);
            } else return fail(std.fmt.allocPrint(ctx.allocator, "unknown option '{s}'", .{arg}) catch "unknown option");
        }
        var value = try ctx.client.metadata().listAccesses(ctx.allocator, .{
            .envZId = env_zid,
            .shareToken = share_token,
        });
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "create")) {
        var env_zid: ?[]const u8 = null;
        var share_token: ?[]const u8 = null;
        var bind_address: ?[]const u8 = null;
        var description: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--env-zid")) {
                env_zid = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--share-token")) {
                share_token = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--bind-address")) {
                bind_address = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--description")) {
                description = try flagValue(ctx, &parsed, arg);
            } else return fail(std.fmt.allocPrint(ctx.allocator, "unknown option '{s}'", .{arg}) catch "unknown option");
        }
        var value = try ctx.client.share().access(ctx.allocator, .{
            .envZId = env_zid orelse return fail("--env-zid is required"),
            .shareToken = share_token orelse return fail("--share-token is required"),
            .bindAddress = bind_address orelse return fail("--bind-address is required"),
            .description = description,
        });
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "delete")) {
        var env_zid: ?[]const u8 = null;
        var share_token: ?[]const u8 = null;
        var frontend_token: ?[]const u8 = null;
        while (parsed.next()) |arg| {
            if (std.mem.eql(u8, arg, "--env-zid")) {
                env_zid = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--share-token")) {
                share_token = try flagValue(ctx, &parsed, arg);
            } else if (std.mem.eql(u8, arg, "--frontend-token")) {
                frontend_token = try flagValue(ctx, &parsed, arg);
            } else return fail(std.fmt.allocPrint(ctx.allocator, "unknown option '{s}'", .{arg}) catch "unknown option");
        }
        try ctx.client.share().unaccess(ctx.allocator, .{
            .frontendToken = frontend_token orelse return fail("--frontend-token is required"),
            .envZId = env_zid orelse return fail("--env-zid is required"),
            .shareToken = share_token orelse return fail("--share-token is required"),
        });
        return ctx.stdout.print("access deleted\n", .{});
    }
    return fail(std.fmt.allocPrint(ctx.allocator, "unknown access subcommand '{s}'", .{sub}) catch "unknown access subcommand");
}

// --------------------------------------------------------------------
// agent
// --------------------------------------------------------------------

fn runAgent(ctx: *Context, args: []const []const u8) !void {
    try requireToken(ctx);
    var parsed = Args{ .items = args };
    const sub = parsed.next() orelse
        return fail("agent requires a subcommand: ping, status");
    const env_zid = parsed.next() orelse
        return fail(std.fmt.allocPrint(ctx.allocator, "agent {s} requires <env_zid>", .{sub}) catch "agent requires <env_zid>");

    if (std.mem.eql(u8, sub, "ping")) {
        var value = try ctx.client.agent().ping(ctx.allocator, env_zid);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "status")) {
        var value = try ctx.client.agent().remoteStatus(ctx.allocator, env_zid);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    return fail(std.fmt.allocPrint(ctx.allocator, "unknown agent subcommand '{s}'", .{sub}) catch "unknown agent subcommand");
}

// --------------------------------------------------------------------
// admin
// --------------------------------------------------------------------

fn runAdmin(ctx: *Context, args: []const []const u8) !void {
    try requireToken(ctx);
    var parsed = Args{ .items = args };
    const sub = parsed.next() orelse
        return fail("admin requires a subcommand: frontends, namespaces, organizations, get-name");

    if (std.mem.eql(u8, sub, "frontends")) {
        var value = try ctx.client.admin().listFrontends(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "namespaces")) {
        var value = try ctx.client.admin().listNamespaces(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "organizations")) {
        var value = try ctx.client.admin().listOrganizations(ctx.allocator);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    if (std.mem.eql(u8, sub, "get-name")) {
        const namespace_token = parsed.next() orelse
            return fail("admin get-name requires <namespace_token>");
        const name = parsed.next() orelse
            return fail("admin get-name requires <name>");
        var value = try ctx.client.admin().getName(ctx.allocator, namespace_token, name);
        defer value.deinit();
        return printJson(ctx, value.value);
    }
    return fail(std.fmt.allocPrint(ctx.allocator, "unknown admin subcommand '{s}'", .{sub}) catch "unknown admin subcommand");
}

// --------------------------------------------------------------------
// metrics
// --------------------------------------------------------------------

fn runMetrics(ctx: *Context, args: []const []const u8) !void {
    try requireToken(ctx);
    var parsed = Args{ .items = args };
    const sub = parsed.next() orelse
        return fail("metrics requires a subcommand: account, environment, share");

    var duration: ?[]const u8 = null;
    var id: ?[]const u8 = null;
    while (parsed.next()) |arg| {
        if (std.mem.eql(u8, arg, "--duration")) {
            duration = try flagValue(ctx, &parsed, arg);
        } else if (id == null) {
            id = arg;
        } else return fail("unexpected extra argument");
    }

    var value = if (std.mem.eql(u8, sub, "account"))
        try ctx.client.metadata().getAccountMetrics(ctx.allocator, duration)
    else if (std.mem.eql(u8, sub, "environment"))
        try ctx.client.metadata().getEnvironmentMetrics(ctx.allocator, id orelse return fail("metrics environment requires <env_id>"), duration)
    else if (std.mem.eql(u8, sub, "share"))
        try ctx.client.metadata().getShareMetrics(ctx.allocator, id orelse return fail("metrics share requires <share_token>"), duration)
    else
        return fail(std.fmt.allocPrint(ctx.allocator, "unknown metrics subcommand '{s}'", .{sub}) catch "unknown metrics subcommand");
    defer value.deinit();
    return printJson(ctx, value.value);
}

// --------------------------------------------------------------------
// helpers
// --------------------------------------------------------------------

fn flagValue(ctx: *Context, parsed: *Args, name: []const u8) error{Usage}![]const u8 {
    const value = parsed.next() orelse
        return fail(std.fmt.allocPrint(ctx.allocator, "{s} requires a value", .{name}) catch "flag requires a value");
    if (Args.isFlag(value))
        return fail(std.fmt.allocPrint(ctx.allocator, "{s} requires a value", .{name}) catch "flag requires a value");
    return value;
}

fn promptPassword(ctx: *Context) error{Usage}![]const u8 {
    ctx.stderr.print("password: ", .{}) catch {};
    ctx.stderr.flush() catch {};
    var stdin_buffer: [512]u8 = undefined;
    var stdin = std.Io.File.Reader.init(std.Io.File.stdin(), ctx.io, &stdin_buffer);
    const line = stdin.interface.takeDelimiterExclusive('\n') catch
        return fail("no password provided");
    return std.mem.trim(u8, line, " \t\r");
}

fn requireToken(ctx: *Context) error{Usage}!void {
    if (ctx.client.token() == null) {
        return fail("an account token is required: pass --token or set ZROK2_API_TOKEN");
    }
}

fn printJson(ctx: *Context, value: anytype) !void {
    try std.json.Stringify.value(value, .{ .whitespace = .indent_2 }, ctx.stdout);
    try ctx.stdout.writeByte('\n');
}

fn printUsage(w: *Io.Writer) !void {
    try w.print(
        \\{s}
        \\Command line client for zrok, built on the zrok-zig SDK.
        \\
        \\Usage: zigrok [--api URL] [--token TOKEN] <COMMAND>
        \\
        \\Options:
        \\  --api <URL>      Controller endpoint [env: ZROK2_API_ENDPOINT]
        \\                   [default: https://api-v2.zrok.io]
        \\  --token <TOKEN>  Account API token [env: ZROK2_API_TOKEN]
        \\  -h, --help       Print help
        \\  -V, --version    Print version
        \\
        \\Commands:
        \\  version        Show the controller version (GET /api/v2/versions)
        \\  configuration  Show the public service configuration (no authentication)
        \\  overview       Show the account overview
        \\  account        Account operations (invite, verify, login)
        \\  env            Environment operations (enable, disable)
        \\  share          Share operations (list, get, create, update, delete, names,
        \\                 namespaces, create-name)
        \\  access         Private access operations (list, create, delete)
        \\  agent          Environment agent operations (ping, status)
        \\  admin          Controller administration (frontends, namespaces, organizations,
        \\                 get-name)
        \\  metrics        Metrics (account, environment, share)
        \\
        \\Outputs JSON unless stated otherwise. Authentication uses the account API
        \\token (--token or ZROK2_API_TOKEN); the controller endpoint defaults to the
        \\zrok.io service (--api or ZROK2_API_ENDPOINT).
        \\
    , .{version_string});
}

/// Formats API errors with hints for the most common causes, mirroring the
/// other zrok clients.
fn printErrorWith(stderr: *Io.Writer, err: anyerror, client: ?*const zrok.ZrokClient) !void {
    switch (err) {
        error.Usage => {
            if (usage_error) |message| {
                try stderr.print("error: {s}\n", .{message});
            } else {
                try stderr.print("error: invalid usage\n", .{});
            }
            try stderr.print("run 'zigrok --help' for usage\n", .{});
        },
        error.Api => {
            const detail = client.?.lastApiError();
            try stderr.print("error: zrok api error ({d}): {s}\n", .{ detail.status, detail.message });
            switch (detail.status) {
                401 => try stderr.print("hint: authenticate with --token or the ZROK2_API_TOKEN environment variable\n", .{}),
                502 => try stderr.print("hint: the environment agent is unreachable; is it enrolled and running?\n", .{}),
                else => {},
            }
        },
        else => {
            try stderr.print("error: {s}\n", .{@errorName(err)});
        },
    }
}

fn printError(stderr: *Io.Writer, err: anyerror) !void {
    return printErrorWith(stderr, err, null);
}
