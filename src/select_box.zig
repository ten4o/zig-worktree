const std = @import("std");
const AnsiBuffer = @import("ansi_buffer.zig").AnsiBuffer;
const Box = @import("box.zig").Box;
const ansi = @import("ansi_codes.zig");
const Key = @import("key.zig").Key;

//
pub const SBModel = struct {
    const Self = @This();

    isEmptyFn: *const fn (self: *const Self) bool,
    lengthFn: *const fn (self: *const Self) usize,
    itemsFn: *const fn (self: *Self) [][]const u8,
    orderedRemoveFn: *const fn (self: *Self, index: usize) void,
    findFn: *const fn (self: *const Self, substr: []const u8, start_index: ?usize) ?usize,

    pub fn isEmpty(self: *const Self) bool {
        return self.isEmptyFn(self);
    }
    pub fn length(self: *const Self) usize {
        return self.lengthFn(self);
    }
    pub fn items(self: *Self) [][]const u8 {
        return self.itemsFn(self);
    }
    pub fn orderedRemove(self: *Self, index: usize) void {
        self.orderedRemoveFn(self, index);
    }
    pub fn find(self: *const Self, substr: []const u8, start_index: ?usize) ?usize {
        return self.findFn(self, substr, start_index);
    }
};

// implements SBModel
pub const StringSliceModel = struct {
    const Self = @This();
    sb_model: SBModel,
    str_slice: [][]const u8,

    pub fn init(str_slice: [][]const u8) Self {
        return .{
            .sb_model = .{
                .isEmptyFn = isEmpty,
                .lengthFn = length,
                .itemsFn = items,
                .orderedRemoveFn = orderedRemove,
                .findFn = find,
            },
            .str_slice = str_slice,
        };
    }
    pub fn isEmpty(model: *const SBModel) bool {
        const self = @as(*const Self, @fieldParentPtr("sb_model", model));
        return self.str_slice.len <= 0;
    }
    pub fn length(model: *const SBModel) usize {
        const self = @as(*const Self, @fieldParentPtr("sb_model", model));
        return self.str_slice.len;
    }
    pub fn items(model: *SBModel) [][]const u8 {
        const self = @as(*Self, @fieldParentPtr("sb_model", model));
        return self.str_slice;
    }
    pub fn orderedRemove(model: *SBModel, index: usize) void {
        _ = model;
        _ = index;
        std.debug.panic("Not implemented!", .{});
    }
    pub fn find(model: *const SBModel, substr: []const u8, start_index: ?usize) ?usize {
        const self = @as(*const Self, @fieldParentPtr("sb_model", model));

        var indx: usize = 0;
        var end_index: usize = self.str_slice.len;

        if (start_index) |si| {
            indx = (si + 1) % self.str_slice.len;
        }

        while (indx != end_index) {
            if (std.mem.indexOf(u8, self.str_slice[indx], substr)) |_| {
                return indx;
            }
            indx += 1;
        }
        if (start_index) |si| {
            if (si != self.str_slice.len - 1){
                indx = 0;
                end_index = si;
                while (indx != end_index) {
                    if (std.mem.indexOf(u8, self.str_slice[indx], substr)) |_| {
                        return indx;
                    }
                    indx += 1;
                }
            }
        }
        return null;
    }
};

pub const SelectBox = struct {
    const Self = @This();

    box: Box,
    model: *SBModel,
    selected: usize,
    view_offset: usize,
    view_size: usize,
    empty_text: []const u8,
    key_up: Key = undefined,
    key_down: Key = undefined,

    pub fn init(top: u16, left: u16, width: u16, max_height: u16, model: *SBModel) Self {
        var height = max_height - 4;
        if (height > model.length()) {
            height = @intCast(model.length());
        }
        return .{
            .box = .{
                .top = top,
                .left = left,
                .width = width,
                .height = height + 4,
                .title = null,
            },
            .model = model,
            .empty_text = "empty",
            .selected = 0,
            .view_offset = 0,
            .view_size = height,
        };
    }

    pub fn setTitle(self: *Self, text: []const u8) *Self {
        self.box.setTitle(text);
        return self;
    }

    pub fn setEmptyText(self: *Self, text: []const u8) *Self {
        self.empty_text = text;
        return self;
    }

    pub fn setKeys(self: *Self, comptime key_up: Key, comptime key_down: Key) *Self {
        self.key_up = key_up;
        self.key_down = key_down;
        return self;
    }

    pub fn isEmpty(self: *const Self) bool {
        return self.model.isEmpty();
    }

    pub fn onNewRow(self: *Self) void {
        // TODO: if height too large then don't increase
        self.box.height += 1;
        self.view_size += 1;
    }

    pub fn getSelectedIndex(self: *const Self) usize {
        return self.selected + self.view_offset;
    }

    pub fn selectByIndex(self: *Self, index: usize) void {
        self.view_offset = @divTrunc(index, self.view_size) * self.view_size;
        self.selected = index % self.view_size;
    }

    pub fn getSelectedItem(self: *const Self) []const u8 {
        return self.model.items()[self.getSelectedIndex()];
    }

    pub fn deleteSelected(self: *Self) void {
        if (self.isEmpty()) return;
        const num_items = self.model.length();
        _ = self.model.orderedRemove(self.getSelectedIndex());
        if (self.selected >= num_items - 1 and self.selected != 0) {
            self.selected -= 1;
        }
        if (self.box.height - 4 == self.view_size) {
            self.box.height -= 1;
            self.view_size -= 1;
        } else {
            if (self.view_offset > 0) {
                self.view_offset -= 1;
            }
        }
    }

    pub fn draw(self: *Self, stdout: anytype) !void {
        var buf = AnsiBuffer(256).init();
        try self.box.draw(stdout);

        if (self.isEmpty()) {
            buf.cursorPos(@intCast(self.box.top + 2), self.box.left + 1);
            _ = try stdout.write(buf.toSlice());
            _ = try stdout.write(self.empty_text);
        } else for (self.model.items()[self.view_offset..(self.view_offset + self.view_size)], 0..) |line, i| {
            buf.cursorPos(@intCast(self.box.top + i + 2), self.box.left + 1);
            if (i == self.selected) {
                buf.setBackground(@intFromEnum(ansi.Color.C256.blue));
            }
            _ = try stdout.write(buf.toSlice());
            if (line.len > self.box.width - 2) {
                _ = try stdout.write(line[0 .. self.box.width - 2]);
            } else {
                _ = try stdout.write(line);
            }
            if (i == self.selected) {
                buf.reset();
                buf.setDefault();
                _ = try stdout.write(buf.toSlice());
            }
            buf.reset();
        }
    }

    pub fn onKeyDown(self: *Self, ch: Key, stdout: anytype) !void {
        if (self.isEmpty()) return;

        const num_items = self.model.length();

        if (ch == self.key_down) {
            if (self.selected == self.view_size - 1) {
                if (self.view_size == num_items or (self.view_offset + self.selected >= num_items - 1)) {
                    self.selected = 0;
                    self.view_offset = 0;
                } else {
                    self.view_offset += 1;
                }
            } else {
                self.selected += 1;
            }
            try self.draw(stdout);
        } else if (ch == self.key_up) {
            if (self.selected > 0) {
                self.selected -= 1;
            } else {
                if (self.view_offset > 0) {
                    self.view_offset -= 1;
                } else {
                    self.view_offset = num_items - self.view_size;
                    self.selected = self.view_size - 1;
                }
            }
            try self.draw(stdout);
        }
    }
};
