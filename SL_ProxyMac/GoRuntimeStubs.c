// Mac Catalyst only. Go's runtime (inside Libbox.xcframework) calls these two functions from
// _x_cgo_init on Apple arm64. Go ships empty versions only for GOOS=ios; gomobile builds the
// Catalyst slice as GOOS=darwin, so the linker reports them undefined:
//   "_darwin_arm_init_mach_exception_handler", "_darwin_arm_init_thread_exception_port"
// They are no-ops in Go's own iOS build (runtime/cgo/gcc_signal_ios_nolldb.c), so defining them
// as no-ops here is equivalent. Harmless on x86_64, where nothing references them.
void darwin_arm_init_thread_exception_port(void) {}
void darwin_arm_init_mach_exception_handler(void) {}
