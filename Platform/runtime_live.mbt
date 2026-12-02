/// - **Overlay**: raii-async — Live signal-cancellation registration for `Runtime` via `moonbitlang/core/async/signal` on `native` and `wasm`.

///|
fn live_map_signal(sig : ProcessSignal) -> @signal.Signal {
  match sig {
    SigInt => SIGINT
    SigTerm => SIGTERM
    SigHup => SIGHUP
    SigBreak => SIGBREAK
  }
}

///|
fn runtime_install_signals(signals : ArrayView[ProcessSignal]) -> Unit {
  let mapped : Array[@signal.Signal] = Array(capacity=signals.length())
  for s in signals {
    mapped.push(live_map_signal(s))
  }
  @signal.set_global_cancellation_signals(ReadOnlyArray::from_array(mapped))
}

///|
fn host_platform_current() -> HostPlatform {
  if @async.platform is MacOS {
    MacOS
  } else if @async.platform is Windows {
    Windows
  } else {
    Linux
  }
}
