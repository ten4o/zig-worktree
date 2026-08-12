const AnsiBuffer = @import("ansi_buffer.zig").AnsiBuffer;
const ansi = @import("ansi_codes.zig");
const Key = @import("key.zig").Key;

pub const InputField = struct {
    const Self = @This();

    const Event = enum {
        CANCEL,
        COMMIT,
        CONTINUE,
    };

    top: u16,
    left: u16,
    width: u16,
    cur_pos: u16,
    input_buf: [256]u8,

    pub fn init() Self {
        return .{
            .top = 0,
            .left = 0,
            .width = 0,
            .cur_pos= 0,
            .input_buf = undefined,
        };
    }

    pub fn reset(self: *Self, top: u16, left: u16, width: u16) void {
        self.top = top;
        self.left = left;
        self.width = width;
        self.cur_pos = 0;
    }

    pub fn draw(self: *const Self, stdout: anytype) !void {
        var buf = AnsiBuffer(256).init();
        buf.cursorPos(self.top, self.left);
        buf.fill(" ", self.width);
        buf.cursorPos(self.top, self.left);
        buf.showCursor();
        buf.concat(&[_]u8{'/'});
        _ = try stdout.write(buf.toSlice());
    }

    pub fn undraw(self: *const Self, stdout: anytype) !void {
        var buf = AnsiBuffer(512).init();
        buf.hideCursor();
        buf.cursorPos(self.top, self.left);
        buf.fill(" ", self.width);
        _ = try stdout.write(buf.toSlice());
    }

    pub fn getInput(self: *const Self) []const u8 {
        return self.input_buf[0..self.cur_pos];
    }

    pub fn onKeyDown(self: *Self, key: Key, stdout: anytype) !Event {
        var buf = AnsiBuffer(256).init();
        switch (key) {
            .ESC => return .CANCEL,
            .ENTER => return .COMMIT,
            .BACKSPACE => {
                if (self.cur_pos == 0) return .CONTINUE;
                buf.cursorPos(self.top, self.left + self.cur_pos);
                buf.concatChar(' ');
                buf.cursorPos(self.top, self.left + self.cur_pos);
                self.cur_pos -= 1;
                _ = try stdout.write(buf.toSlice());
            },
            else => {
                const ch = @intFromEnum(key);

                if (ch < ' ') return .CONTINUE;
                if (self.cur_pos >= self.input_buf.len) return .CONTINUE;

                self.input_buf[self.cur_pos] = ch;
                self.cur_pos += 1;
                buf.cursorPos(self.top, self.left + self.cur_pos);
                buf.concatChar(ch);
                _ = try stdout.write(buf.toSlice());
            }
        }
        return .CONTINUE;
    }
};


