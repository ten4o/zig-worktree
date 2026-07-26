const std = @import("std");
const builtin = @import("builtin");
const git2 = @import("git2.zig");
const select_box = @import("select_box.zig");

const Allocator = std.mem.Allocator;
const ansi = @import("ansi_codes.zig");
const AnsiBuffer = @import("ansi_buffer.zig").AnsiBuffer;
const AnsiTerminal = @import("ansi_terminal.zig").AnsiTerminal;
const InputField = @import("input_field.zig").InputField;
const StringArrayList = std.ArrayList([]const u8);
const SelectBox = select_box.SelectBox;
const StringSliceModel = select_box.StringSliceModel;

const impkey = @import("key.zig");
const KEY_BIND = @import("key_bind.zig");

pub fn main(init: std.process.Init) !u8 {
    const allocator = std.heap.c_allocator;
    const io = init.io;

    try git2.init();
    defer git2.deinit();

    var term = try AnsiTerminal.init(io);
    defer term.deinit();

    var app = App.init(allocator, &init, &term);

    try app.open();
    defer app.deinit();

    try app.eventLoop();

    return app.exit_code;
}

const App = struct {
    const Focus = enum { MAIN_SB, BRANCH_SB, SEARCH_INPUT };

    io: std.Io,
    proc_init: *const std.process.Init,
    allocator: Allocator,
    stderr: std.Io.File,
    repo: git2.GitRepo,
    wt_list: WorktreeList,
    main_sb: SelectBox,
    term: *AnsiTerminal,
    focus: Focus,
    prev_focus: Focus,
    branch_sb: ?SelectBox,
    branch_list: ?[][]const u8,
    br_sb_model: ?StringSliceModel,
    exit_code: u8 = 1,
    remote_bl: bool = false,
    width: u16 = undefined,
    left: u16 = undefined,
    search_input: InputField,
    last_found_index: ?usize = null,
    temp_dir: ?std.Io.Dir = null,

    fn init(allocator: Allocator, pinit: *const std.process.Init, term: *AnsiTerminal) App {
        return .{
            .io = pinit.io,
            .proc_init = pinit,
            .allocator = allocator,
            .stderr = std.Io.File.stderr(),
            .repo = .{ .allocator = allocator },
            .wt_list = undefined, // see open()
            .main_sb = undefined, // see open()
            .term = term,
            .focus = .MAIN_SB,
            .prev_focus = .MAIN_SB,
            .branch_sb = null,
            .branch_list = null,
            .br_sb_model = null,
            .search_input = InputField.init(),
        };
    }

    // two step initialisation: I cannot figure our how to do everything in init()
    fn open(self: *App) !void {
        self.temp_dir = try self.discoverTempDir();
        try self.repo.open(".");
        self.wt_list = try WorktreeList.init(self.allocator, &self.repo);
        self.width = self.calculateWidth();
        self.left = @intCast(@divTrunc(self.term.size.width - self.width, 2));
        self.main_sb = SelectBox.init(10, self.left, self.width, @intCast(self.term.size.height - 11), self.wt_list.asSBModel());
        _ = self.main_sb
            .setKeys(KEY_BIND.UP, KEY_BIND.DOWN)
            .setEmptyText("No worktrees found in this repository.")
            .setTitle("Select git worktree");

        // change CWD so it's possible to deleted it
        var repo_dir = try std.Io.Dir.openDirAbsolute(self.io, self.repo.path.?, .{});
        defer repo_dir.close(self.io);
        try std.process.setCurrentDir(self.io, repo_dir);
    }

    fn deinit(self: *App) void {
        if (self.branch_list) |branch_list| {
            for (branch_list) |item| {
                self.allocator.free(item);
            }
            self.allocator.free(branch_list);
            self.branch_list = null;
        }
        self.wt_list.deinit();
        self.repo.close();
        self.* = undefined;
    }

    fn discoverTempDir(self: *const App) !std.Io.Dir {
        const temp_vars = [_][]const u8{ "TMPDIR", "TEMP", "TMP" };
        inline for (temp_vars) |temp_var| {
            if (self.proc_init.environ_map.get(temp_var)) |temp_path| {
                return std.Io.Dir.openDirAbsolute(self.io, temp_path, .{});
            }
        }
        return std.Io.Dir.openDirAbsolute(self.io, "/tmp", .{});
    }

    fn writeTempFile(self: *const App, text: []const u8) !u8 {
        try self.temp_dir.?.writeFile(self.io, .{ .sub_path = "zig-worktree.path", .data = text });
        return 0;
    }

    fn calculateWidth(self: *const App) u16 {
        return if (self.term.size.width > 80)
            @intCast(self.term.size.width - @divTrunc(self.term.size.width, 10))
        else
            @intCast(self.term.size.width - 2);
    }

    fn debugPrint(self: *const App, comptime y: usize, comptime fmt: []const u8, args: anytype) !void {
        var buf2: [256]u8 = undefined;
        var abuf = AnsiBuffer(256).init();
        abuf.cursorPos(y, 5);
        abuf.concat( try std.fmt.bufPrint(&buf2, fmt, args) ); 
        try self.term.stdout.write(abuf.toSlice());
    }

    fn eventLoop(self: *App) !void {
        try self.main_sb.draw(self.term.stdout);

        var buf: [32]u8 = undefined;
        while (true) {
            const bread = try self.term.read(&buf);
            if (builtin.mode == .Debug) {
                try self.debugPrint(5, "[{d}]{{ {x},{x},{x},{x} }}", .{bread, buf[0], buf[1], buf[2], buf[3]});
            }

            var parsed_num: usize = 0;
            while (parsed_num < bread) {
            var num: usize = undefined;
            const key = impkey.parseInput(buf[parsed_num..bread], &num);
            parsed_num += num;

            switch (self.focus) {
                .MAIN_SB => {
                    const rc = try self.handleMainSb(key);
                    if (rc == 0) {
                        return;
                    }
                },
                .BRANCH_SB => {
                    const rc = try self.handleBranchSb(key);
                    if (rc == 0) {
                        self.focus = .MAIN_SB;
                        try self.branch_sb.?.box.clear(self.term.stdout);
                        try self.main_sb.draw(self.term.stdout);
                    }
                },
                .SEARCH_INPUT => {
                    const rc = try self.handleSearchInput(key);
                    if (rc == 0) {
                        self.focus = self.prev_focus;
                    }
                },
            }
            }
        }
    }

    fn handleMainSb(self: *App, key: impkey.Key) !u8 {
        try self.main_sb.onKeyDown(key, self.term.stdout);
        switch (key) {
            KEY_BIND.QUIT1, KEY_BIND.QUIT2 => {
                return 0;
            },
            KEY_BIND.SELECT1, KEY_BIND.SELECT2 => {
                if (!self.main_sb.isEmpty()) {
                    const selectedWT = self.main_sb.getSelectedItem();
                    var split_it = std.mem.splitScalar(u8, selectedWT, ' ');
                    const wt_path = split_it.first();
                    self.exit_code = try self.writeTempFile(wt_path);
                    return 0;
                }
            },
            KEY_BIND.ADD_NEW => {
                self.remote_bl = false;
                try self.showBranchSelectBox(self.remote_bl);
                self.focus = .BRANCH_SB;
            },
            KEY_BIND.DELETE => {
                if (!self.main_sb.isEmpty()) {
                    const dialog_top = self.main_sb.box.top + self.main_sb.box.height - 2;
                    const dialog_left = self.main_sb.box.left + 2;
                    var wt = self.wt_list.list.items[self.main_sb.getSelectedIndex()];
                    if (wt.isMain()) {
                        const text = "Main worktree cannot be deleted!";
                        try statusMessage(dialog_top, dialog_left, text, self.term.stdout);
                    } else {
                        const text = try std.fmt.allocPrint(self.allocator, "Deleting worktree {s} ... Are you sure? (y/n)", .{wt.name});
                        defer self.allocator.free(text);
                        const yn = try ynDialog(dialog_top, dialog_left, text, self.term);
                        if (yn == 'y') {
                            if (wt.delete()) {
                                try self.main_sb.box.clear(self.term.stdout);
                                self.main_sb.deleteSelected();
                            } else |err| {
                                var errbuf: [1024]u8 = undefined;
                                var iostderr = self.stderr.writer(self.io, &errbuf).interface;
                                try iostderr.print("error {}\n", .{err});
                            }
                        }
                        try self.main_sb.draw(self.term.stdout);
                    }
                }
            },
            else => {},
        }
        return 1;
    }

    fn handleBranchSb(self: *App, key: impkey.Key) !u8 {
        try self.branch_sb.?.onKeyDown(key, self.term.stdout);
        switch (key) {
            KEY_BIND.QUIT1, KEY_BIND.QUIT2 => {
                return 0;
            },
            KEY_BIND.SELECT1, KEY_BIND.SELECT2 => {
                if (!self.branch_sb.?.isEmpty()) {
                    var branch_name = self.branch_sb.?.getSelectedItem();
                    if (self.remote_bl) {
                        const remote_branch_name = branch_name;
                        branch_name = deriveLocalBranchName(remote_branch_name);
                        try self.repo.checkoutRemoteBranch(remote_branch_name, branch_name);
                    }

                    if (self.wt_list.findByBranchName(branch_name)) |_| {
                        const dialog_top = self.branch_sb.?.box.top + self.branch_sb.?.box.height - 2;
                        const dialog_left = self.branch_sb.?.box.left + 2;
                        const text = "This branch is already binded to a worktree.";
                        try statusMessage(dialog_top, dialog_left, text, self.term.stdout);
                    } else {
                        const worktree_name = try deriveWorktreeName(self.allocator, branch_name);
                        defer self.allocator.free(worktree_name);

                        const path = try std.fmt.allocPrintSentinel(self.allocator, "../{s}", .{worktree_name}, 0);
                        defer self.allocator.free(path);

                        const newwt = try self.repo.addWorktree(worktree_name, branch_name, path);
                        try self.wt_list.appendOne(newwt);
                        self.main_sb.onNewRow();
                        return 0;
                    }
                }
            },
            KEY_BIND.REMOTE_TOGGLE => {
                self.remote_bl = if (self.remote_bl) false else true;
                try self.showBranchSelectBox(self.remote_bl);
            },
            KEY_BIND.SEARCH => {
                const top = self.branch_sb.?.box.top + self.branch_sb.?.box.height - 2;
                const left = self.branch_sb.?.box.left + 2;
                self.last_found_index = null;
                self.search_input.reset(top, left, self.branch_sb.?.box.width - 4);
                try self.search_input.draw(self.term.stdout);
                self.prev_focus = .BRANCH_SB;
                self.focus = .SEARCH_INPUT;
            },
            KEY_BIND.SEARCH_NEXT => {
                if (self.last_found_index) |start_index| {
                    const inp = self.search_input.getInput();
                    if (self.branch_sb.?.model.find(inp, start_index)) |indx| {
                        self.last_found_index = indx;
                        self.branch_sb.?.selectByIndex(indx);
                        try self.branch_sb.?.draw(self.term.stdout);
                    }
                }
            },
            else => {},
        }
        return 1;
    }

    fn handleSearchInput(self: *App, key: impkey.Key) !u8 {
        const rc = try self.search_input.onKeyDown(key, self.term.stdout);
        if (rc == .CANCEL) {
            try self.search_input.undraw(self.term.stdout);
            self.search_input.reset(0, 0, 0);
        } else 
        if (rc == .COMMIT) {
            try self.search_input.undraw(self.term.stdout);
            const inp = self.search_input.getInput();

            if (self.branch_sb.?.model.find(inp, null)) |indx| {
                self.last_found_index = indx;
                self.branch_sb.?.selectByIndex(indx);
                try self.branch_sb.?.draw(self.term.stdout);
            } else {
                const dialog_top = self.branch_sb.?.box.top + self.branch_sb.?.box.height - 2;
                const dialog_left = self.branch_sb.?.box.left + 2;
                const text = "String not found";
                try statusMessage(dialog_top, dialog_left, text, self.term.stdout);
            }
        } else return 1;

        return 0;
    }

    fn showBranchSelectBox(self: *App, remote: bool) !void {
        if (self.branch_list) |branch_list| {
            for (branch_list) |item| {
                self.allocator.free(item);
            }
            self.allocator.free(branch_list);
            try self.branch_sb.?.box.clear(self.term.stdout);
        }
        self.branch_list = try self.repo.getBranchList(remote);
        self.br_sb_model = StringSliceModel.init(self.branch_list.?);
        self.branch_sb = SelectBox.init(12, self.left + 5, self.width - 10, @intCast(self.term.size.height - 12), &self.br_sb_model.?.sb_model);
        _ = self.branch_sb.?
            .setKeys(KEY_BIND.UP, KEY_BIND.DOWN)
            .setEmptyText("No branches found in this repository.")
            .setTitle("Select git branch to convert to worktree");
        try self.branch_sb.?.draw(self.term.stdout);
    }
};

const WorktreeList = struct {
    sb_model: select_box.SBModel,
    list: git2.GitWorktreeArrayList,
    str_list: StringArrayList,
    allocator: Allocator,
    max_path_width: usize,

    fn init(allocator: Allocator, repo: *git2.GitRepo) !WorktreeList {
        var self: WorktreeList = .{
            .sb_model = .{
                .isEmptyFn = &WorktreeList.isEmpty,
                .lengthFn = &WorktreeList.length,
                .itemsFn = &WorktreeList.items,
                .orderedRemoveFn = &WorktreeList.orderedRemove,
                .findFn = &WorktreeList.find,
            },
            .str_list = undefined,
            .list = undefined,
            .allocator = allocator,
            .max_path_width = 0,
        };

        self.list = try repo.getWorktreeList();
        self.max_path_width = 0;
        for (self.list.items) |*wt| {
            if (wt.path.len > self.max_path_width) {
                self.max_path_width = wt.path.len;
            }
        }

        self.str_list = try StringArrayList.initCapacity(self.allocator, self.list.items.len * 2);
        for (self.list.items) |*wt| {
            self.str_list.addOneAssumeCapacity().* = try formatWorktree(self.allocator, wt.*, self.max_path_width + 1);
        }
        return self;
    }

    fn deinit(self: *WorktreeList) void {
        for (self.str_list.items) |item| {
            self.allocator.free(item);
        }
        self.str_list.deinit(self.allocator);

        for (self.list.items) |*item| {
            item.deinit();
        }
        self.list.deinit(self.allocator);
        self.* = undefined;
    }

    fn findByBranchName(self: WorktreeList, name: []const u8) ?*git2.GitWorktree {
        for (self.list.items) |*wt_item| {
            if (std.mem.eql(u8, wt_item.branch_name, name)) {
                return wt_item;
            }
        }
        return null;
    }

    fn asSBModel(self: *WorktreeList) *select_box.SBModel {
        return &self.sb_model;
    }
    fn appendOne(self: *WorktreeList, wt: git2.GitWorktree) !void {
        const width = @max(wt.path.len, self.max_path_width + 1);
        const as_text = try formatWorktree(self.allocator, wt, width);
        try self.str_list.append(self.allocator, as_text);
        try self.list.append(self.allocator, wt);
    }

    fn isEmpty(model: *const select_box.SBModel) bool {
        const self: *const WorktreeList = @fieldParentPtr("sb_model", model);
        return self.str_list.items.len <= 0;
    }
    fn length(model: *const select_box.SBModel) usize {
        const self: *const WorktreeList = @fieldParentPtr("sb_model", model);
        return self.str_list.items.len;
    }
    fn items(model: *select_box.SBModel) [][]const u8 {
        const self: *WorktreeList = @fieldParentPtr("sb_model", model);
        return self.str_list.items;
    }
    fn orderedRemove(model: *select_box.SBModel, index: usize) void {
        const self: *WorktreeList = @fieldParentPtr("sb_model", model);
        var wt = self.list.orderedRemove(index);
        wt.deinit();
        const str = self.str_list.orderedRemove(index);
        self.allocator.free(str);
    }
    fn find(model: *const select_box.SBModel, substr: []const u8, start_index: ?usize) ?usize {
        _ = model;
        _ = substr;
        _ = start_index;
        std.debug.panic("Not implemented!", .{});
    }
};

fn formatWorktree(allocator: Allocator, wt: git2.GitWorktree, width: usize) ![]const u8 {
    var buf: [1024]u8 = undefined;
    const max_width = @min(buf.len, width);
    const cur_path_width = @min(buf.len, wt.path.len);
    @memcpy(buf[0..cur_path_width], wt.path);
    @memset(buf[wt.path.len..max_width], ' ');
    return std.fmt.allocPrint(allocator, "{s} {s} [{s}]\n", .{ buf[0..width], wt.oid_as_str[0..6], wt.branch_name });
}

fn ynDialog(top: u16, left: u16, text: []const u8, term: *AnsiTerminal) !u8 {
    var abuf = AnsiBuffer(1024).init();
    abuf.cursorPos(top, left);
    abuf.concat(text);
    try term.stdout.write(abuf.toSlice());
    var kbuf: [32]u8 = undefined;
    while (true) {
        const bread = try term.stdin.read(&kbuf);
        if (bread == 1 and (kbuf[0] == 'y' or kbuf[0] == 'n')) {
            return kbuf[0];
        }
    }
}

fn statusMessage(top: u16, left: u16, text: []const u8, stdout: anytype) !void {
    var abuf = AnsiBuffer(1024).init();
    abuf.cursorPos(top, left);
    abuf.setColor(@intFromEnum(ansi.Color.C256.bright_white));
    abuf.setBackground(@intFromEnum(ansi.Color.C256.red));
    abuf.concat(text);
    abuf.setDefault();
    try stdout.write(abuf.toSlice());
}


fn deriveLocalBranchName(branch_name: []const u8) []const u8 {
    var pos: usize = 0;
    while (branch_name[pos] != '/') : (pos += 1) {}
    return branch_name[pos + 1 ..];
}

fn deriveWorktreeName(allocator: Allocator, branch_name: []const u8) ![]const u8 {
    const name = try allocator.dupeZ(u8, branch_name);
    for (name) |*ch| {
        if (ch.* == '/' or ch.* == '\\') {
            ch.* = '-';
        }
    }
    return name;
}
