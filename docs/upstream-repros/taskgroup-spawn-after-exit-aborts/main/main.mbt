///|
/// Spawning into a TaskGroup after with_task_group has returned aborts the
/// whole process. There is no API to ask whether a group is still alive, and
/// no non-aborting variant of spawn.
async fn main {
  let saved : Ref[@async.TaskGroup?] = { val: None, }
  @async.with_task_group(group => saved.val = Some(group))
  println("with_task_group returned; spawning into the saved group")
  if saved.val is Some(group) {
    group.spawn_bg(() => println("child ran"))
  }
  println("not reached")
}
