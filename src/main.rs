use std::path::PathBuf;
use std::sync::{OnceLock, RwLock};

use anyhow::Context;
use askama::Template;
use axum::body::Bytes;
use axum::http::StatusCode;
use axum::response::Html;
use axum::{routing::get, Router};
use chrono::{Local, NaiveDate};
use tokio::net::TcpListener;

mod schedule;

static PAGE: RwLock<String> = RwLock::new(String::new());
static DATA_DIR: OnceLock<PathBuf> = OnceLock::new();

#[derive(Template)]
#[template(path = "upload.html")]
struct UploadPage;

#[derive(Template)]
#[template(path = "page.html")]
struct PageTemplate {
    days: Vec<DayView>,
}

struct DayView {
    heading: String,
    lessons: Vec<schedule::Lesson>,
}

/// Build the schedule HTML: drop past days, format headings, render templates.
fn render_page(days: Vec<schedule::Day>) -> anyhow::Result<String> {
    let today = Local::now().date_naive();
    let mut views = Vec::new();
    for day in days {
        let date = NaiveDate::parse_from_str(&day.date, "%Y-%m-%d")
            .with_context(|| format!("bad date in schedule: {}", day.date))?;
        if date < today {
            continue;
        }
        views.push(DayView {
            heading: date.format("%a, %-d %b %Y").to_string(),
            lessons: day.lessons,
        });
    }
    Ok(PageTemplate { days: views }.render()?)
}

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
    DATA_DIR.set(cfg.data_dir.clone()).unwrap();

    let app = Router::new()
        .route("/", get(index))
        .route("/upload", get(upload_page).post(upload));

    let listener = TcpListener::bind(("127.0.0.1", cfg.port)).await?;
    println!(
        "wsb-plan listening on http://{} | data_dir={}",
        listener.local_addr()?,
        cfg.data_dir.display()
    );
    axum::serve(listener, app).await?;
    Ok(())
}

async fn upload_page() -> Html<String> {
    Html(UploadPage.render().unwrap())
}

async fn upload(body: Bytes) -> StatusCode {
    // Crash on non-CSV (xlsx is a zip: "PK" local-file-header magic) for now.
    assert!(
        !body.starts_with(b"PK"),
        "non-CSV upload not supported yet (looks like xlsx)"
    );

    let days = schedule::parse_schedule(&body[..]).expect("parse schedule");

    let dir = DATA_DIR.get().expect("data dir set at startup");
    std::fs::write(dir.join("schedule.csv"), &body).expect("write csv");

    let html = render_page(days).expect("render page");
    *PAGE.write().unwrap() = html;

    StatusCode::NO_CONTENT
}

async fn index() -> Html<String> {
    let page = PAGE.read().unwrap();
    if page.is_empty() {
        Html("<p>no schedule uploaded yet</p>".to_string())
    } else {
        Html(page.clone())
    }
}
