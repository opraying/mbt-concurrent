///|
priv struct OxItem {
  name : String
  qty : Int32
}

///|
fn ox_item_schema() -> @Schema.Schema[OxItem] {
  @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("qty", @Schema.Schema::int()),
    build=(name, qty) => { name, qty, },
    deconstruct=i => (i.name, i.qty),
  )
}

///|
fn ox_find(j : Json, path : Array[String]) -> Json? {
  let mut cur = j
  for key in path {
    guard cur is Object(m) && m.get(key) is Some(next) else { return None }
    cur = next
  }
  Some(cur)
}

///|
test "OpenAPI exports struct objects with additionalProperties false (Effect onExcessProperty: error)" {
  // Effect 4.1.7 OpenApi.fromApi for Struct({ name: String, qty: Int }) gives
  // the same object (its Int adds safe-integer bounds, see the schema oracle)
  let create = @HttpApi.HttpApiEndpoint::post("create", "/items")
    .set_payload(ox_item_schema())
    .add_success(ox_item_schema().annotate(identifier="Item"), status=201)
  let api = @HttpApi.HttpApi::make("Items")
    .add(@HttpApi.HttpApiGroup::make("items").add(create))
    .add_schema("Extra", ox_item_schema())
  let spec = @HttpApi.OpenApi::from_api(api).to_json()
  let payload = ox_find(spec, [
    "paths", "/items", "post", "requestBody", "content", "application/json", "schema",
  ])
  assert_eq(
    payload.unwrap_or(Json::null()).stringify(),
    "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"qty\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"name\",\"qty\"],\"additionalProperties\":false}",
  )
  assert_eq(
    ox_find(spec, ["components", "schemas", "Item", "additionalProperties"]),
    Some(Json::boolean(false)),
  )
  assert_eq(
    ox_find(spec, ["components", "schemas", "Extra", "additionalProperties"]),
    Some(Json::boolean(false)),
  )
}
