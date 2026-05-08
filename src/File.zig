const File = @This();

const std = @import("std");
const Handle = std.Io.File.Handle;

handle: Handle,

pub fn init(h: Handle) File {
    return File{.handle = h};
}

pub fn write(f: File, str: []const u8) !void {
    const hr = std.c.write(f.handle, str.ptr, str.len);
    if (hr < 0) return error.FileWriteError;
}

pub fn read(f: File, buf: []u8) !usize {
    const hr = std.c.read(f.handle, buf.ptr, buf.len);
    if (hr < 0) return error.FileReadError;
    return @intCast(hr);
}

