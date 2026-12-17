use crate::{Finding, SAMPLE, privacy, runner::fixture, unavailable};
use anyhow::{Context, Result, bail, ensure};
use atspi::{
    CoordType, Interface, ObjectRefOwned as Ref, Role, State, StateSet,
    proxy::{
        accessible::AccessibleProxy,
        action::ActionProxy,
        bus::{BusProxy, StatusProxy},
        component::ComponentProxy,
        editable_text::EditableTextProxy,
        text::TextProxy,
        value::ValueProxy,
    },
};
use serde_json::{Value, json};
use std::{collections::VecDeque, env, time::Duration};
use tokio::time::{sleep, timeout};
use zbus::{Connection, proxy::CacheProperties};

// Never cache live state or names between listing and invoking an object.
macro_rules! proxy {
    ($kind:ident,$bus:expr,$obj:expr) => {
        $kind::builder($bus)
            .destination($obj.name_as_str().context("null object")?)?
            .path($obj.path_as_str())?
            .cache_properties(CacheProperties::No)
            .build()
            .await?
    };
}

pub async fn status() -> Finding {
    let bus = Connection::session().await.map_err(unavailable)?;
    let p = StatusProxy::new(&bus).await.map_err(unavailable)?;
    Ok(
        json!({"IsEnabled":p.is_enabled().await.map_err(unavailable)?,"ScreenReaderEnabled":p.screen_reader_enabled().await.map_err(unavailable)?}),
    )
}
async fn connect() -> Result<Connection> {
    let session = Connection::session().await?;
    let address = BusProxy::new(&session).await?.get_address().await?;
    Ok(zbus::connection::Builder::address(address.as_str())?
        .build()
        .await?)
}

struct Node {
    id: Ref,
    role: Role,
    name: String,
    states: StateSet,
    row: Value,
}
async fn app(bus: &Connection, pid: u32) -> Result<Ref> {
    let registry = AccessibleProxy::builder(bus)
        .destination("org.a11y.atspi.Registry")?
        .cache_properties(CacheProperties::No)
        .build()
        .await?;
    let dbus = zbus::fdo::DBusProxy::new(bus).await?;
    for candidate in registry.get_children().await?.into_iter().take(128) {
        if let Some(name) = candidate.name()
            && dbus
                .get_connection_unix_process_id(name.clone().into())
                .await
                .ok()
                == Some(pid)
        {
            return Ok(candidate);
        }
    }
    Err(unavailable("application PID absent from accessibility bus"))
}
async fn walk(bus: &Connection, pid: u32, gtk: bool) -> Result<Vec<Node>> {
    let mut queue = VecDeque::from([app(bus, pid).await?]);
    let mut nodes = vec![];
    while let Some(id) = queue.pop_front() {
        let a = proxy!(AccessibleProxy, bus, id);
        let role = a.get_role().await?;
        let number = nodes.len() + 1;
        if role == Role::PasswordText {
            // Do not ask even for the name or descend into a secure subtree.
            nodes.push(Node {
                id: id.clone(),
                role,
                name: String::new(),
                states: StateSet::empty(),
                row: json!({"number":number,"role":"PasswordText","blocked":true}),
            });
            continue;
        }
        let states = a.get_state().await?;
        if states.contains(State::Defunct) {
            continue;
        }
        let name: String = a.name().await?.chars().take(100).collect();
        let interfaces = a.get_interfaces().await?;
        let mut row = json!({"number":number,"role":format!("{role:?}"),"name":name,"states":format!("{states:?}"),"interfaces":format!("{interfaces:?}")});
        if interfaces.contains(Interface::Component) {
            let component = proxy!(ComponentProxy, bus, id);
            row["screen"] = json!(component.get_extents(CoordType::Screen).await.ok());
            row["window"] = json!(component.get_extents(CoordType::Window).await.ok());
        }
        if interfaces.contains(Interface::Action) {
            let actions = proxy!(ActionProxy, bus, id).get_actions().await?;
            row["actions"] = json!(
                actions
                    .into_iter()
                    .take(10)
                    .map(|x| x.name)
                    .collect::<Vec<_>>()
            );
        }
        if interfaces.contains(Interface::Value) {
            row["value"] = json!(proxy!(ValueProxy, bus, id).current_value().await.ok());
        } else if gtk && name == "Zen plain" && interfaces.contains(Interface::Text) {
            row["value"] = json!(proxy!(TextProxy, bus, id).get_text(0, 80).await?);
        }
        let budget = 150 - number - queue.len();
        if budget > 0 {
            for child in a.get_children().await?.into_iter().take(budget) {
                if child.name_as_str() == id.name_as_str() && !child.is_null() {
                    queue.push_back(child)
                }
            }
        }
        nodes.push(Node {
            id: id.clone(),
            role,
            name,
            states,
            row,
        });
    }
    Ok(nodes)
}

async fn list(bus: &Connection, pid: u32, gtk: bool) -> Result<Vec<Node>> {
    timeout(Duration::from_millis(1500), walk(bus, pid, gtk))
        .await
        .map_err(|_| unavailable("1.5 s tree budget exhausted"))?
}
fn rows(nodes: &[Node]) -> Value {
    json!(nodes.iter().map(|n| &n.row).collect::<Vec<_>>())
}
pub async fn sample(name: &str) -> Finding {
    let pid = env::var(format!("ZEN_{}_PID", name.to_uppercase()))
        .map_err(|_| unavailable("no controlled toolkit fixture"))?
        .parse()?;
    let bus = connect().await.map_err(unavailable)?;
    let nodes = list(&bus, pid, false).await?;
    if nodes.len() < 2 {
        return Err(unavailable("application root only"));
    }
    Ok(rows(&nodes))
}

fn enabled(states: StateSet) -> bool {
    states.contains(State::Sensitive) && !states.contains(State::Defunct)
}
async fn current(bus: &Connection, node: &Node) -> Result<bool> {
    if node.role == Role::PasswordText || !enabled(node.states) {
        return Ok(false);
    }
    let a = proxy!(AccessibleProxy, bus, node.id);
    Ok(a.get_role().await? == node.role
        && enabled(a.get_state().await?)
        && a.name().await? == node.name
        && a.get_index_in_parent().await? >= 0)
}

pub async fn check(name: &str) -> Finding {
    let status = fixture("status")?;
    let bus = connect().await.map_err(unavailable)?;
    let pid = status["pid"].as_u64().context("fixture pid")? as u32;
    let nodes = list(&bus, pid, true).await?;
    let named = |label: &str| {
        nodes
            .iter()
            .find(|n| n.name == label)
            .with_context(|| format!("missing {label}"))
    };
    match name {
        "GTK controls" => {
            ensure!(nodes.len() > 1, "application root only");
            Ok(rows(&nodes))
        }
        "password refusal" => {
            let protected = nodes.iter().any(|n| n.role == Role::PasswordText);
            let risk = if protected {
                privacy::Window::Password
            } else {
                privacy::Window::Uninspected
            };
            ensure!(!privacy::authorize(true, &[risk]));
            ensure!(
                protected,
                "password not exposed as PasswordText; capture refused anyway"
            );
            Ok(json!("PasswordText subtree skipped and capture refused"))
        }
        "action and stale" => {
            let disabled = named("Zen disabled")?;
            ensure!(!current(&bus, disabled).await?, "disabled target accepted");
            let button = named("Zen press")?;
            ensure!(current(&bus, button).await?);
            let action = proxy!(ActionProxy, &bus, button.id);
            ensure!(action.do_action(0).await?, "Action refused");
            sleep(Duration::from_millis(350)).await;
            ensure!(fixture("status")?["presses"] == 1, "no fixture activation");
            let after = list(&bus, pid, true).await?;
            ensure!(
                !after.iter().any(|n| n.id == button.id),
                "old button still listed"
            );
            ensure!(
                !current(&bus, button).await.unwrap_or(false),
                "stale button accepted"
            );
            Ok(json!("one Action, disabled and detached controls refused"))
        }
        _ => {
            let entry = named("Zen plain")?;
            ensure!(current(&bus, entry).await? && entry.states.contains(State::Editable));
            ensure!(
                proxy!(EditableTextProxy, &bus, entry.id)
                    .set_text_contents(SAMPLE)
                    .await?
            );
            ensure!(current(&bus, entry).await?);
            // The fixture reports its text over its own channel, which can lag the AT-SPI write
            // under a slow X server: give it a second before calling the round trip wrong.
            let text = proxy!(TextProxy, &bus, entry.id);
            let mut read = String::new();
            let mut shown = Value::Null;
            let mut count = 0;
            for _ in 0..10 {
                // Read by length: under Xvfb, GTK answered "" to the usual "to the end" (-1).
                count = text.character_count().await?;
                read = text.get_text(0, count).await?;
                shown = fixture("status")?["text"].clone();
                if read == SAMPLE && shown == SAMPLE {
                    return Ok(json!(read));
                }
                sleep(Duration::from_millis(100)).await;
            }
            // Both are the fixture's own sample text, so they are safe to print.
            bail!(
                "Unicode round trip differed: AT-SPI read {read:?} ({count} characters), fixture shows {shown}"
            )
        }
    }
}
