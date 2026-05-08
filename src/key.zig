pub const Key = enum(u8) {
    pub fn from(ch: u8) Key { return @enumFromInt(ch); }

    UNKNOWN = 0,
    TAB = 0x08,
    ENTER = 0x0d,
    ESC = 0x1b,
    SPACE = 0x20,
    BACKSPACE = 0x7f,
    ARROW_UP,
    ARROW_DOWN,
    ARROW_RIGHT,
    ARROW_LEFT,
    _,
};

pub fn parseInput(ibuf: []const u8, parsed_num: *usize) Key {
    const k: Key = @enumFromInt(ibuf[0]); 
    if (k == Key.ESC) {
        // TODO parse ESC codes
        if (ibuf.len > 1 and ibuf[1] == 0x5b) {
            parsed_num.* = 3;
            return switch(ibuf[2]) {
                0x41 => .ARROW_UP,
                0x42 => .ARROW_DOWN,
                0x43 => .ARROW_RIGHT,
                0x44 => .ARROW_LEFT,
                else => .UNKNOWN,
            };
        }
    }
    parsed_num.* = 1;
    return k;
}

