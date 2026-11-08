//! Plate: Shlok's food log in an encrypted SQLite database on crabcake.
//!
//! `food serve` runs as the `health` system user: it syncs with the iPhone app over HTTP and
//! answers agents on a Unix socket. Every other subcommand is a client of that socket, so the
//! database and its key never leave the service. `seed-usda` and `health-refresh` do their
//! downloading and Health reading as the caller, then hand the results to the service.

mod catalog;
mod cli;
mod db;
mod goals;
mod healthpull;
mod help;
mod http;
mod nutrients;
mod off;
mod service;
mod socket;
mod store;
mod time;
mod usda;

use std::process::ExitCode;
use std::sync::Arc;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args.first().map(String::as_str) {
        Some("serve") if !cli::wants_help(&args) => serve(),
        _ => {
            // `food --help | head` should end quietly, not panic on the closed pipe. Only the
            // CLI: the service must survive a client that hangs up.
            unsafe { libc::signal(libc::SIGPIPE, libc::SIG_DFL) };
            cli::run(&args)
        }
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("food: {error}");
            ExitCode::FAILURE
        }
    }
}

fn serve() -> Result<(), String> {
    if db::key()?.is_none() && std::env::var_os("FOOD_ALLOW_PLAINTEXT").is_none() {
        return Err("no database key: run under systemd with the food-key credential".to_string());
    }
    let db = db::open()?;
    if store::get(&db, "goals", "current")?.is_none() {
        store::put(&db, "goals", &goals::default_row())?;
    }
    let state = Arc::new(db::State::new(db));
    socket::spawn(state.clone())?;
    eprintln!("socket {}, database {}", socket::path().display(), db::path().display());
    http::serve(state)
}
