const std = @import("std");

// Although this function looks imperative, note that its job is to
// declaratively construct a build graph that will be executed by an external
// runner.
pub fn build(b: *std.Build) void {
    // Standard target options allows the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});

    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});
    const keep_frame_pointers = b.option(bool, "frame-pointers", "Keep frame pointers (accurate profiler stacks)") orelse false;

    // We will also create a module for our other entry point, 'main.zig'.
    const exe_mod = b.createModule(.{
        // `root_source_file` is the Zig "entry point" of the module. If a module
        // only contains e.g. external object files, you can make this `null`.
        // In this case the main source file is merely a path, however, in more
        // complicated build scripts, this could be a generated file.
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        // Profilers (samply) unwind by following frame pointers; optimized builds omit
        // them by default, which produces bogus call stacks. See scripts/profile.sh.
        .omit_frame_pointer = if (keep_frame_pointers) false else null,
    });

    // FSEvents (macOS file system change notifications) comes from CoreServices.
    const c_translate = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });
    const c_mod = c_translate.createModule();
    c_mod.linkFramework("CoreServices", .{});
    // Zig only finds the macOS SDK for a native build. To cross-compile (say, x86_64 on an
    // arm64 Mac), pass `-Dsdk=$(xcrun --show-sdk-path)`: it is searched for frameworks here.
    if (b.option([]const u8, "sdk", "macOS SDK path, needed to cross-compile")) |sysroot| {
        const frameworks: std.Build.LazyPath = .{ .cwd_relative = b.pathJoin(&.{ sysroot, "System/Library/Frameworks" }) };
        const headers: std.Build.LazyPath = .{ .cwd_relative = b.pathJoin(&.{ sysroot, "usr/include" }) };
        c_translate.addSystemFrameworkPath(frameworks);
        c_translate.addSystemIncludePath(headers);
        c_mod.addSystemFrameworkPath(frameworks);
        c_mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sysroot, "usr/lib" }) });
    }
    exe_mod.addImport("c", c_mod);

    // Search counters (children visited and pruned, bytes fed, finals scored), printed
    // after every query. Off by default: they cost a little in the hot loop.
    const options = b.addOptions();
    // The daemon reports its release version (build.zig.zon) in every response.
    options.addOption([]const u8, "version", @import("build.zig.zon").version);
    options.addOption(bool, "stats", b.option(bool, "stats", "Count and print search work per query") orelse false);
    exe_mod.addOptions("build_options", options);

    // This creates another `std.Build.Step.Compile`, but this one builds an executable
    // rather than a static library.
    const exe = b.addExecutable(.{
        .name = "something",
        .root_module = exe_mod,
    });

    // This declares intent for the executable to be installed into the
    // standard location when the user invokes the "install" step (the default
    // step when running `zig build`).
    b.installArtifact(exe);

    // This *creates* a Run step in the build graph, to be executed when another
    // step is evaluated that depends on it. The next line below will establish
    // such a dependency.
    const run_cmd = b.addRunArtifact(exe);

    // By making the run step depend on the install step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    // This is not necessary, however, if the application depends on other installed
    // files, this ensures they will be present and in the expected location.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    run_cmd.addPassthruArgs();

    // This creates a build step. It will be visible in the `zig build --help` menu,
    // and can be selected like this: `zig build run`
    // This will evaluate the `run` step rather than the default, which is "install".
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // The daemon and its Raycast front end (raycast/) are opt-in: the default
    // install step builds only the REPL. `zig build daemon` builds zig-out/bin/something-daemon,
    // `zig build run-daemon -- [root]` runs it.
    const daemon_mod = b.createModule(.{
        .root_source_file = b.path("src/daemon.zig"),
        .target = target,
        .optimize = optimize,
        .omit_frame_pointer = if (keep_frame_pointers) false else null,
    });
    daemon_mod.addImport("c", c_mod);
    daemon_mod.addOptions("build_options", options);
    const daemon_exe = b.addExecutable(.{
        .name = "something-daemon",
        .root_module = daemon_mod,
    });
    const install_daemon = b.addInstallArtifact(daemon_exe, .{});
    b.step("daemon", "Build the query daemon").dependOn(&install_daemon.step);

    const run_daemon = b.addRunArtifact(daemon_exe);
    run_daemon.step.dependOn(&install_daemon.step);
    run_daemon.addPassthruArgs();
    b.step("run-daemon", "Run the query daemon").dependOn(&run_daemon.step);

    const exe_unit_tests = b.addTest(.{
        .root_module = exe_mod,
    });

    const run_exe_unit_tests = b.addRunArtifact(exe_unit_tests);

    // Similar to creating the run step earlier, this exposes a `test` step to
    // the `zig build --help` menu, providing a way for the user to request
    // running the unit tests.
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_exe_unit_tests.step);
}
