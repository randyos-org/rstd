# Hot reload

`rstd.debug.reload` lets a running program load a new build of one of its libraries without ending. Three modules together make it:

| Module | What it does |
| --- | --- |
| `rstd.debug.reload` | finds that the library file was rebuilt and is done being written (`Watch`), copies it with its PDB into a numbered folder of its own (`copy`), and deletes the older folders (`prune`) |
| `rstd.dll` | opens a copy and looks up its functions (`rstd.dll.Dll`: `open`, `lookup`) |
| `rstd.debug.layout` | a hash of the layout of a type, with every type it reaches, so both sides can check that they still agree on the memory they share |

It is written for Windows, where a loaded DLL and a PDB a debugger holds cannot be written over, so a build could never finish while its output runs. The copying works on any OS; `copy` checks PE images and their PDBs and takes other formats as they are.

RIPTIDE uses it for its interface (`src/gui/live.zig` and `src/__interface__.zig` in riptide-editor/riptide), and its design explains the measurements and the reasons behind every rule below (`docs/design.md`, "Hot reload of its own code").

## The shape of a program

- **A host** (the `.exe`): owns the window or main loop, the allocator, the threads that last, and the memory of the state. It never looks inside the state.
- **A component** (a `.dll`): the code you want to change while it runs. It exports one `callconv(.c)` function that returns a table of `callconv(.c)` function pointers and two layout hashes.
- **Between them** only plain data and `callconv(.c)` functions cross.

The release build can link the component in directly (`@import`), so one source makes both the single executable and the split debug build; only where the table comes from differs.

## The host's loop

```zig
const rstd = @import("rstd");
const reload = rstd.debug.reload;

// once, at the start
try reload.prune(gpa, io, "live", 0); // copies left by an earlier run
var watch: reload.Watch = .init(io, "app-ui.dll");
var table = try load(gpa, io); // as below

// from the main loop, a few times a second, between frames
if (watch.look(io)) |stamp| {
    if (load(gpa, io)) |next| {
        watch.take(stamp);
        table = next; // see "The state" first
        reload.prune(gpa, io, "live", 2) catch {};
    } else |_| {
        // not whole yet: the build is still writing; look again later,
        // and give up (watch.take) after a number of tries
    }
}

fn load(gpa: Allocator, io: std.Io) !*const Table {
    const path = try reload.copy(gpa, io, "app-ui.dll", "live");
    defer gpa.free(path);
    var lib = try rstd.dll.Dll.open(path); // never closed: see the rules
    const Get = *const fn (out: *Exports) callconv(.c) bool;
    const get = lib.lookup(Get, "appInterface") orelse return error.NotLoaded;
    var out: Exports = undefined;
    if (!get(&out)) return error.OutOfMemory;
    if (out.shared != shared_hash) return error.OtherInterface;
    return out.table;
}
```

- `Watch.look` gives a new file only once two looks a few hundred milliseconds apart see the same size and time, so a file still being written is passed over. It gives the same file again until `take`.
- `copy` returns `error.NotWhole` while the image is cut off or its PDB belongs to another build; try again at the next look.
- Call `look` only where no function of the component is running, such as the message loop of the host, and not inside a modal loop or while the mouse is held.

## The component's side

```zig
const layout = @import("rstd").debug.layout;

export fn appInterface(out: *Exports) callconv(.c) bool {
    out.* = .{
        .table = &table,
        .shared = layout.hashNodes(gpa, &.{ layout.of(Table), layout.of(Shared) }) catch return false,
        .state = layout.hash(gpa, State) catch return false,
    };
    return true;
}
```

Compute the same `shared` hash in the host from the same types, and compare:

- **`shared` differs**: the table or what the host shares changed. Refuse the DLL and keep running the old one; the user restarts to take it.
- **`state` is the same**: hand the new code the state as it is.
- **`state` differs**: the old code writes the state in a form of its own (RIPTIDE writes ZON with `std.zon.stringify`), the new code reads it into its own types, and only then does the old code let go. If anything fails, keep the old code and the old state.

## The rules

- **Never unload an old DLL.** Pointers to its functions and strings may still be held somewhere; leaving it loaded costs its size per reload and keeps them valid. `prune` skips folders whose library is still loaded.
- **Only `callconv(.c)` functions cross**, and both sides must be built by the same back end (LLVM for both, on Zig 0.17.1). The Zig calling convention differs between its back ends.
- **Errors do not cross.** Each compilation numbers errors its own way, so a function in the table returns a plain value or an enum, and the caller makes an error of it on its own side. The same goes for state kept across frames: store an enum or the name of the error, not an error. `rstd.debug.layout` hashes an error set with its numbers, so a type holding one counts as changed between two compilations.
- **Do not share an `std.Io`** across the line: its functions return errors. Let the component make its own.
- **Allocators** may cross when their functions return no errors, as those of a general-purpose allocator do. Do not keep the `allocator()` of an arena; make it where it is used.
- **Pointers into the component kept across frames** (function tables, interfaces, callbacks) must be set again after each reload, from one place in the code.
- **Globals in the component start again** at each reload; keep only constants and caches there.
- **Threads that outlive a frame** run the host code: start them in the host, and give the component the object, not the thread.
- **Debug information**: each copy sits in a folder of its own with its PDB, since an image names its PDB by file name alone. A debugger can then show lines of both the host and the reloaded code.

## Building

The component is a dynamic library (`b.addLibrary(.{ .linkage = .dynamic, ... })`) built from the same sources as the release. Run `zig build --watch` for it while the host runs; every build it finishes, the host picks up. C libraries are best put in a DLL of their own that both sides load once, since they change with a version, not with an edit.
