/// - **Overlay**: entry — `todo` binary: runs the Cli under `@Platform.Runtime::run_main` (SIGTERM/SIGINT cancel the program, exit codes from the Exit).

///|
async fn main {
  @Platform.Runtime::run_main(
    (_env, _scope) => {
      @Concurrent.Exit::from_outcome(@todo.cli().run(version=@todo.version))
    },
    render_error=e => e.message(),
    error_exit_code=e => e.exit_code(),
  )
}
