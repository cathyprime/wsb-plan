use std::path::PathBuf;
use std::sync::RwLock;

use axum::response::Html;
use axum::{routing::get, Router};
use tokio::net::TcpListener;

static PAGE: RwLock<String> = RwLock::new(String::new());

struct Config {
    data_dir: PathBuf,
    port: u16,
}

impl Config {
    fn from_env() -> anyhow::Result<Self> {
        let data_dir = std::env::var("WSB_PLAN_DATA_DIR")
            .unwrap_or_else(|_| "/tmp/wsb_plan".to_string())
            .into();
        let port = match std::env::var("WSB_PLAN_PORT") {
            Ok(s) => s.parse().map_err(|_| anyhow::anyhow!("invalid WSB_PLAN_PORT: {s:?}"))?,
            Err(_) => 8000,
        };
        Ok(Self { data_dir, port })
    }
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let cfg = Config::from_env()?;
    std::fs::create_dir_all(&cfg.data_dir)?;

    let app = Router::new().route("/", get(index));

    let listener = TcpListener::bind(("127.0.0.1", cfg.port)).await?;
    println!(
        "wsb-plan listening on http://{} | data_dir={}",
        listener.local_addr()?,
        cfg.data_dir.display()
    );
    axum::serve(listener, app).await?;
    Ok(())
}

async fn index() -> Html<String> {
    let page = PAGE.read().unwrap();
    if page.is_empty() {
        Html("<p>no schedule uploaded yet</p>".to_string())
    } else {
        Html(page.clone())
    }
}
