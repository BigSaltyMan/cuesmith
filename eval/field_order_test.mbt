///|
test "field order: canonical comparison does not encode observation" {
  let a = mk_field("a", mk_int(1))
  let z = mk_field("z", mk_int(2))
  let az = @eval.StructValue::normalized([a, z], [], [], false)
  let za = @eval.StructValue::normalized([z, a], [], [], false)
  assert_eq(az.fields.map(fn(f) { f.name }), ["a", "z"])
  assert_eq(za.fields.map(fn(f) { f.name }), ["a", "z"])
  assert_eq(az.iteration_order.indices(), [0, 1])
  assert_eq(za.iteration_order.indices(), [1, 0])
  assert_true(az == za)
  let left : @eval.Value = Struct(az)
  let right : @eval.Value = Struct(za)
  assert_true(left == right)
}

///|
fn iter_result_keys(root : @eval.Value, key : String) -> Array[String] {
  match lookup_regular_field(root, key) {
    Some(List(list)) =>
      list.elems.map(fn(elem) {
        match elem {
          String(s) => s
          _ => "<not a string>"
        }
      })
    _ => []
  }
}

///|
test "field order: each instance keeps its own order across repeated reads" {
  let v = @eval.eval_source(
    (
      #|one: {z: 1, a: 2}
      #|two: {a: 2, z: 1}
      #|first: [for k, _ in one { k }]
      #|second: [for k, _ in two { k }]
      #|third: [for k, _ in one { k }]
    ),
  )
  assert_false(v.is_bottom())
  assert_eq(iter_result_keys(v, "first"), ["z", "a"])
  assert_eq(iter_result_keys(v, "second"), ["a", "z"])
  assert_eq(iter_result_keys(v, "third"), ["z", "a"])
}

///|
test "field order: embedded fields, dormant reservations, computed names and filters" {
  let v = @eval.eval_source(
    (
      #|part: {z: 1, a: 2}
      #|label: "dynamic"
      #|s: {q: 1, part, if false { future: 1 }, (label): 1, opt?: int, _hide: 4, #Def: 2, t: 3, future: 1}
      #|keys: [for k, _ in s { k }]
    ),
  )
  assert_false(v.is_bottom())
  assert_eq(iter_result_keys(v, "keys"), [
    "q", "z", "a", "future", "t", "dynamic",
  ])
}

///|
test "field order: an unfulfilled required field is not quietly skipped" {
  let v = @eval.eval_source(
    (
      #|s: {z!: int, a: 1}
      #|keys: [for k, _ in s { k }]
    ),
  )
  assert_true(v.is_bottom())
}

///|
test "BA01 public order copies caller inputs and returns independent indices" {
  let input = [1, 0]
  let order = @eval.StructIteration::from_indices(input)
  input[0] = 0
  let out = order.indices()
  out[0] = 0
  assert_eq(order.indices(), [1, 0])
}
