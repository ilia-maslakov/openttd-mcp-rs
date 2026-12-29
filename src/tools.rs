//! The tools an agent can call: their input rules and what each one asks of the game.

use std::sync::OnceLock;

use serde_json::{json, Map, Value};

use crate::client::Client;
use crate::copy;
use crate::error::{Error, Result};
use crate::help;

const MAX_RESULT_BYTES: usize = 1 << 20;

/// Planning takes intents and constraints. Tiles are for the planner to choose.
const FORBIDDEN_IN_PLANS: [&str; 7] = ["tile", "tiles", "tile_list", "tileList", "path", "waypoints", "route_tiles"];

/// Names, descriptions, and input schemas, as `tools/list` returns them.
pub fn definitions() -> &'static [Value] {
    static TOOLS: OnceLock<Vec<Value>> = OnceLock::new();
    TOOLS.get_or_init(|| serde_json::from_str(include_str!("tools.json")).expect("tools.json is valid"))
}

/// What came of a tool call. A failed one is still an answer the agent should read.
#[derive(Debug)]
pub struct Outcome {
    pub text: String,
    pub is_error: bool,
}

/// Runs a tool. An error means that the call itself was wrong or did not reach the game.
pub fn call(client: &Client, name: &str, arguments: Value) -> Result<Outcome> {
    let input = check_input(name, arguments)?;
    if name == "help" {
        let topic = input["topic"].as_str();
        return match help::answer(topic) {
            Some(text) => Ok(Outcome { text, is_error: false }),
            None => Err(Error::new("unknown_topic", format!("There is no command {:?}.{}", topic.unwrap_or_default(), suggestion(topic.unwrap_or_default())))),
        };
    }
    let answer = match name {
        "observe" | "plan" | "apply" => forward(client, name, input)?,
        "execute" => {
            let command = text(&input, "command").to_owned();
            let mut answer = forward(client, name, input)?;
            if let (true, Some(fields)) = (answer.payload["error"]["code"] == "unknown_command", answer.payload.as_object_mut()) {
                fields.insert("hint".to_owned(), Value::from(suggestion(&command).trim().to_owned()));
            }
            answer
        }
        "verify" => {
            let level = input["level"].clone();
            let mut answer = forward(client, "verify", input)?;
            answer.payload = json!({ "requested_level": level, "response": answer.payload });
            answer
        }
        "commission" => {
            let mut params = Map::new();
            for key in ["plan_id", "route_id", "cargo_label"] {
                if let Some(value) = input.get(key) {
                    params.insert(key.to_owned(), value.clone());
                }
            }
            let request = json!({ "command": "commission_route", "company_id": input["company_id"], "params": params });
            let mut answer = forward(client, "execute", request)?;
            answer.payload = json!({ "commissioned": answer.ok, "request": input, "response": answer.payload });
            answer
        }
        "chat" => {
            client.chat(text(&input, "message"))?;
            let note = "OpenTTD does not confirm chat messages, so this tool cannot report success.";
            Answer { correlation_id: "admin-chat-unacknowledged".to_owned(), ok: false, payload: json!({ "correlated": false, "note": note }) }
        }
        "try_on_copy" => {
            let (ok, payload) = copy::try_on_copy(client, &input)?;
            Answer { correlation_id: "copy".to_owned(), ok, payload }
        }
        "rcon" => {
            let command = text(&input, "command");
            let lines = client.rcon(command)?;
            Answer { correlation_id: command.to_owned(), ok: true, payload: json!({ "command": command, "lines": lines, "correlated": true }) }
        }
        _ => return Err(Error::new("unknown_tool", format!("There is no tool {name:?}"))),
    };
    Ok(answer.render())
}

fn suggestion(wrong: &str) -> String {
    let similar = help::similar(wrong);
    let list = "Call help without a topic for the list.";
    if similar.is_empty() {
        format!(" {list}")
    } else {
        format!(" Similar ones: {}. {list}", similar.join(", "))
    }
}

struct Answer {
    correlation_id: String,
    ok: bool,
    payload: Value,
}

impl Answer {
    fn render(self) -> Outcome {
        let text = json!({ "correlation_id": self.correlation_id, "ok": self.ok, "payload": self.payload }).to_string();
        if text.len() > MAX_RESULT_BYTES {
            let text = json!({ "correlation_id": self.correlation_id, "ok": false, "error": "tool_result_too_large" }).to_string();
            return Outcome { text, is_error: true };
        }
        Outcome { text, is_error: !self.ok }
    }
}

fn forward(client: &Client, op: &str, request: Value) -> Result<Answer> {
    let reply = client.request(op, request)?;
    let correlation_id = reply.correlation_id;
    let Some(ok) = reply.payload["ok"].as_bool() else {
        let payload = json!({ "error": "invalid_gamescript_response", "detail": "The GameScript answer has no boolean ok field" });
        return Ok(Answer { correlation_id, ok: false, payload });
    };
    let error = reply.payload["error"].clone();
    let mut payload = match reply.payload {
        Value::Object(mut fields) if fields.contains_key("payload") => fields.remove("payload").unwrap_or_default(),
        whole => whole,
    };
    /* The script gives the reason beside the payload; the agent has to see it. */
    if let (false, false, Some(fields)) = (ok, error.is_null(), payload.as_object_mut()) {
        fields.entry("error").or_insert(error);
    }
    Ok(Answer { correlation_id, ok, payload })
}

fn text<'a>(input: &'a Value, key: &str) -> &'a str {
    input[key].as_str().unwrap_or_default()
}

/// Checks the input against the tool's schema and rules, and fills in the defaults.
pub fn check_input(name: &str, mut input: Value) -> Result<Value> {
    let tool = definitions().iter().find(|tool| tool["name"] == name).ok_or_else(|| Error::new("unknown_tool", format!("There is no tool {name:?}")))?;
    let schema = &tool["inputSchema"];
    let wrong = |detail: String| Error::new("invalid_input", format!("Invalid arguments for tool {name}: {detail}"));
    check(schema, schema, &mut input, name).map_err(wrong)?;
    match name {
        "plan" => {
            for key in ["intent", "policy"] {
                if let Some(found) = find_forbidden(&input[key], key) {
                    return Err(wrong(format!("{found} is not allowed: give an intent and constraints, not tiles or paths")));
                }
            }
        }
        "apply" if input["phase"] == "rollback" => {
            if input.get("target_operation_id").is_none() {
                return Err(wrong("rollback needs target_operation_id".to_owned()));
            }
            if input["target_operation_id"] == input["operation_id"] {
                return Err(wrong("a rollback needs an operation_id of its own, not that of its target".to_owned()));
            }
        }
        "verify" if ["route_id", "plan_id", "operation_id"].iter().filter(|key| input.get(**key).is_some()).count() != 1 => {
            return Err(wrong("give exactly one of route_id, plan_id, or operation_id".to_owned()));
        }
        _ => {}
    }
    Ok(input)
}

fn find_forbidden(value: &Value, path: &str) -> Option<String> {
    match value {
        Value::Object(fields) => fields.iter().find_map(|(key, child)| {
            let path = format!("{path}.{key}");
            if FORBIDDEN_IN_PLANS.contains(&key.as_str()) {
                Some(path)
            } else {
                find_forbidden(child, &path)
            }
        }),
        Value::Array(items) => items.iter().enumerate().find_map(|(index, child)| find_forbidden(child, &format!("{path}[{index}]"))),
        _ => None,
    }
}

/// As much of JSON Schema as tools.json uses. A test makes sure that it uses nothing else.
fn check(root: &Value, schema: &Value, value: &mut Value, path: &str) -> std::result::Result<(), String> {
    if let Some(reference) = schema["$ref"].as_str() {
        let target = reference.strip_prefix('#').and_then(|pointer| root.pointer(pointer)).ok_or("broken schema")?;
        return check(root, target, value, path);
    }
    if let Some(options) = schema["anyOf"].as_array() {
        let kind = kind_of(value);
        let option = options.iter().find(|option| option["type"] == kind || option["type"] == "number" && kind == "integer");
        return check(root, option.ok_or_else(|| format!("{path} has an unsupported value"))?, value, path);
    }
    let expected = schema["type"].as_str().unwrap_or_default();
    if expected == "integer" || expected == "number" {
        /* 5.0 is the same number as 5, but the GameScript tells them apart. */
        if let Some(number) = value.as_f64().filter(|number| value.is_f64() && number.fract() == 0.0 && number.abs() < 1e15) {
            *value = Value::from(number as i64);
        }
    }
    let kind = kind_of(value);
    if kind != expected && !(expected == "number" && kind == "integer") {
        return Err(format!("{path} must be of type {expected}, not {kind}"));
    }
    let limit = |key: &str| schema[key].as_i64();
    match value {
        Value::String(text) => {
            let length = text.chars().count() as i64;
            if limit("minLength").is_some_and(|min| length < min) || limit("maxLength").is_some_and(|max| length > max) {
                return Err(format!("{path} must have {} to {} characters", limit("minLength").unwrap_or(0), limit("maxLength").unwrap_or(i64::MAX)));
            }
            if schema.get("pattern").is_some() && !text.chars().all(|c| c.is_ascii_alphanumeric() || "_.:-".contains(c)) {
                return Err(format!("{path} may only have letters, digits, and _ . : -"));
            }
            if let Some(allowed) = schema["enum"].as_array().filter(|allowed| !allowed.iter().any(|option| option.as_str() == Some(text.as_str()))) {
                let allowed: Vec<_> = allowed.iter().filter_map(Value::as_str).collect();
                return Err(format!("{path} must be one of {}, not {text:?}", allowed.join(", ")));
            }
        }
        Value::Number(number) => {
            let below = limit("minimum").is_some_and(|min| number.as_f64().map_or(true, |number| number < min as f64));
            let above = limit("maximum").is_some_and(|max| number.as_f64().map_or(true, |number| number > max as f64));
            if below || above {
                return Err(format!("{path} is out of range: {number}"));
            }
        }
        Value::Array(items) => {
            if limit("maxItems").is_some_and(|max| items.len() as i64 > max) {
                return Err(format!("{path} has more than {} items", limit("maxItems").unwrap_or(0)));
            }
            for (index, item) in items.iter_mut().enumerate() {
                check(root, &schema["items"], item, &format!("{path}[{index}]"))?;
            }
        }
        Value::Object(fields) => {
            let properties = schema["properties"].as_object();
            for (key, property) in properties.into_iter().flatten() {
                if let Some(default) = property.get("default").filter(|_| !fields.contains_key(key)) {
                    fields.insert(key.clone(), default.clone());
                }
            }
            if let Some(missing) = schema["required"].as_array().into_iter().flatten().filter_map(Value::as_str).find(|key| !fields.contains_key(*key)) {
                return Err(format!("{missing} is missing"));
            }
            for (key, field) in fields.iter_mut() {
                let inner = if properties.is_some() { key.clone() } else { format!("{path}.{key}") };
                match properties.and_then(|properties| properties.get(key)) {
                    Some(property) => check(root, property, field, &inner)?,
                    None if schema["additionalProperties"].is_object() => check(root, &schema["additionalProperties"], field, &inner)?,
                    None => return Err(format!("there is no argument {key:?}")),
                }
            }
        }
        Value::Null | Value::Bool(_) => {}
    }
    Ok(())
}

fn kind_of(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "boolean",
        Value::Number(number) if number.is_f64() => "number",
        Value::Number(_) => "integer",
        Value::String(_) => "string",
        Value::Array(_) => "array",
        Value::Object(_) => "object",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn refused(name: &str, input: Value) -> String {
        check_input(name, input).unwrap_err().message
    }

    #[test]
    fn defaults_are_filled_in_and_nested_values_pass() {
        let input = check_input("execute", json!({ "command": "lay_track", "company_id": 0.0, "params": { "steps": [["x+", 3]], "deep": { "a": [null, true, 1.5, 2.0] } } })).unwrap();
        assert_eq!(input["company_id"].to_string(), "0");
        assert_eq!(input["params"]["steps"], json!([["x+", 3]]));
        assert_eq!(input["params"]["deep"]["a"].to_string(), "[null,true,1.5,2]");
        assert_eq!(check_input("execute", json!({ "command": "x", "company_id": 0 })).unwrap()["params"], json!({}));
        assert_eq!(check_input("observe", json!({ "scope": "map" })).unwrap()["limit"], 64);
    }

    #[test]
    fn mistakes_are_named() {
        assert!(refused("observe", json!({ "scope": "zzz" })).contains("one of map, company"));
        assert!(refused("observe", json!({})).contains("scope is missing"));
        assert!(refused("observe", json!({ "scope": "map", "limit": 257 })).contains("limit is out of range"));
        assert!(refused("observe", json!({ "scope": "map", "limt": 5 })).contains("limt"));
        assert!(refused("execute", json!({ "command": "", "company_id": 0 })).contains("command must have 1 to 128"));
        assert!(refused("execute", json!({ "command": "x", "company_id": "0" })).contains("company_id must be of type integer, not string"));
        assert!(refused("execute", json!({ "command": "x", "company_id": 0, "params": { "a": vec![0; 129] } })).contains("params.a has more than 128"));
        assert!(refused("rcon", json!([])).contains("type object"));
        assert!(refused("nope", json!({})).contains("nope"));
    }

    #[test]
    fn tools_keep_their_own_rules() {
        let plan = json!({ "company_id": 0, "intent": { "from": [{ "tiles": [1] }] } });
        assert!(refused("plan", plan).contains("intent.from[0].tiles"));
        let rollback = |target: Value| json!({ "company_id": 0, "plan_id": "p", "revision": 1, "phase": "rollback", "operation_id": "a", "target_operation_id": target });
        assert!(refused("apply", rollback(json!("a"))).contains("of its own"));
        assert!(check_input("apply", rollback(json!("b"))).is_ok());
        assert!(refused("apply", rollback(json!("b c"))).contains("letters"));
        assert!(refused("verify", json!({ "company_id": 0, "level": "topology" })).contains("exactly one"));
        assert!(check_input("verify", json!({ "company_id": 0, "level": "topology", "plan_id": "p" })).is_ok());
    }

    #[test]
    fn the_schemas_use_only_what_check_understands() {
        fn walk(value: &Value, names: bool) {
            const KNOWN: [&str; 17] = [
                "type", "properties", "required", "additionalProperties", "default", "enum", "minimum", "maximum", "minLength", "maxLength", "pattern", "items", "maxItems", "anyOf", "$ref", "name", "description",
            ];
            match value {
                Value::Object(fields) => {
                    for (key, child) in fields {
                        assert!(names || KNOWN.contains(&key.as_str()), "{key}");
                        if key != "default" || names {
                            walk(child, key == "properties" && !names);
                        }
                    }
                    if let Some(pattern) = fields.get("pattern").filter(|_| !names) {
                        assert_eq!(pattern, "^[A-Za-z0-9_.:-]+$");
                    }
                }
                Value::Array(items) => items.iter().for_each(|item| walk(item, false)),
                _ => {}
            }
        }
        for tool in definitions() {
            walk(&tool["inputSchema"], false);
        }
    }
}
