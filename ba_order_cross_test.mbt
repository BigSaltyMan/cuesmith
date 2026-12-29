///|
test "BA01 BA02 traversal and structural list equality remain independent end to end" {
  let actual = @cuesmith.eval(
    (
      #|import "list"
      #|a:{z:1,x:2}
      #|b:{x:2,z:1}
      #|ka:[for k,_ in a{k}]
      #|kb:[for k,_ in b{k}]
      #|obs:{first:ka,second:kb,u:list.UniqueItems([a,b]),member:list.Contains([a],b)}
    ),
  ).unwrap()
  let expected = @cuesmith.eval(
    (
      #|a:{z:1,x:2}
      #|b:{x:2,z:1}
      #|ka:["z","x"]
      #|kb:["x","z"]
      #|obs:{first:["z","x"],second:["x","z"],u:false,member:true}
    ),
  ).unwrap()
  assert_true(actual == expected)
}

///|
test "BA01 value-moving builtin preserves registration through a discarded plan" {
  let actual = @cuesmith.eval(
    (
      #|import "list"
      #|_s:[{("m"):2,z:1},{z:1,("m"):2,x:3},{m:2,z:1}]
      #|_r:list.Take(_s,2)
      #|x:[for v in _r {[for k,_ in (v & {a:6}) {k}]}]
    ),
  ).unwrap()
  let expected = @cuesmith.eval(
    (
      #|import "list"
      #|_s:[{("m"):2,z:1},{z:1,("m"):2,x:3},{m:2,z:1}]
      #|_r:list.Take(_s,2)
      #|x:[["z","a","m"],["z","x","a","m"]]
    ),
  ).unwrap()
  assert_true(actual == expected)
}

///|
test "BA01 two materializations keep distinct phases across same-valued embedded instances" {
  let got = @cuesmith.eval(
    (
      #|import "list"
      #|_s:[{("m"):2},{m:2},{("m"):2}]
      #|_wrap:[for v in (list.Take(_s,len(_s))) {{v,a:5}}]
      #|x:[for w in (_wrap) {[for k,_ in (w & {b:6,("p"):8}) {k}]}]
    ),
  ).unwrap()
  let expected = @cuesmith.eval(
    (
      #|import "list"
      #|_s:[{("m"):2},{m:2},{("m"):2}]
      #|_wrap:[for v in (list.Take(_s,len(_s))) {{v,a:5}}]
      #|x:[["a","b","m","p"],["m","a","b","p"],["a","b","m","p"]]
    ),
  ).unwrap()
  assert_true(got == expected)
}

///|
test "BA01 stored embedded phases survive nested literal rewrapping without list builtins" {
  let got = @cuesmith.eval(
    (
      #|_s:[{if true{m:2,if true {("n"):6}},z:1}]
      #|_b:[for v in _s {{v,a:5}}]
      #|_c:[for y in (_b) {{y,h:9}}]
      #|x:[for w in (_c) {[for k,_ in (w & {b:6,("p"):8}) {k}]}]
    ),
  ).unwrap()
  let expected = @cuesmith.eval(
    (
      #|_s:[{if true{m:2,if true {("n"):6}},z:1}]
      #|_b:[for v in _s {{v,a:5}}]
      #|_c:[for y in (_b) {{y,h:9}}]
      #|x:[["m","z","a","h","b","p","n"]]
    ),
  ).unwrap()
  assert_true(got == expected)
}

///|
test "BA01 a stored conditional reservation is ordered without inventing a field" {
  let got = @cuesmith.eval(
    (
      #|import "list"
      #|_s:[{if false {m:2},z:1},{z:1}]
      #|_wrap:[for v in (list.Take(_s,len(_s))) {{v,m:2,a:5}}]
      #|x:[for w in (_wrap) {[for k,_ in (w & {b:6,("p"):8}) {k}]}]
    ),
  ).unwrap()
  let expected = @cuesmith.eval(
    (
      #|import "list"
      #|_s:[{if false {m:2},z:1},{z:1}]
      #|_wrap:[for v in (list.Take(_s,len(_s))) {{v,m:2,a:5}}]
      #|x:[["m","z","a","b","p"],["z","m","a","b","p"]]
    ),
  ).unwrap()
  assert_true(got == expected)
}
