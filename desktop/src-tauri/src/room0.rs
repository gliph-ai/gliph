//! The pipe between the webview and room0, the game (`room0/`). The game is
//! its own program. We start it and pass lines: what the webview sends goes to
//! its standard input, what it says comes back as `room0:line` events. What the
//! lines mean is between `web/src/room/game.ts` and `room0/link.gd`.
//!
//! When we quit, the game reads the end of its input and quits too.

use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{channel, Sender};
use std::sync::Mutex;

use tauri::{AppHandle, Emitter, Manager, State};

/// What the game says to us starts with this; the rest is the engine's own log.
const MARK: &str = "room0> ";

#[derive(Default)]
pub struct Room0(Mutex<Option<(u32, Child, Sender<String>)>>);

#[derive(Clone, serde::Serialize)]
struct Line {
    run: u32,
    /// None: the game is gone.
    line: Option<String>,
}

/// `bin/room0 --install` puts the game here.
fn program(app: &AppHandle) -> Option<PathBuf> {
    let p = app.path().app_data_dir().ok()?.join("room0").join(if cfg!(windows) { "room0.exe" } else { "room0" });
    p.is_file().then_some(p)
}

/// False when this computer does not have the game.
#[tauri::command]
pub fn room0_start(app: AppHandle, state: State<Room0>, run: u32) -> Result<bool, String> {
    let Some(path) = program(&app) else { return Ok(false) };
    let mut held = state.0.lock().map_err(|e| e.to_string())?;
    if let Some((_, old, pipe)) = held.take() {
        end(old, pipe);
    }
    let mut child = Command::new(path)
        .env("ROOM0_LINK", "1")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| e.to_string())?;
    let (Some(mut stdin), Some(stdout)) = (child.stdin.take(), child.stdout.take()) else {
        return Err("no pipe to room0".into());
    };
    // Written by a thread of its own: a game that is loading does not read, and
    // the app must not wait for it.
    let (pipe, lines) = channel::<String>();
    std::thread::spawn(move || {
        for line in lines {
            if writeln!(stdin, "{line}").and_then(|_| stdin.flush()).is_err() {
                break;
            }
        }
    });
    *held = Some((run, child, pipe));
    std::thread::spawn(move || {
        for line in BufReader::new(stdout).lines() {
            let Ok(line) = line else { break };
            match line.strip_prefix(MARK) {
                Some(l) => {
                    let _ = app.emit_to("main", "room0:line", Line { run, line: Some(l.into()) });
                }
                None if !line.trim().is_empty() => log::info!("[room0] {line}"),
                None => {}
            }
        }
        // Its own state only: a newer run may be in there by now.
        let state = app.state::<Room0>();
        if let Ok(mut held) = state.0.lock() {
            if held.as_ref().is_some_and(|(r, ..)| *r == run) {
                if let Some((_, child, pipe)) = held.take() {
                    end(child, pipe);
                }
            }
        }
        let _ = app.emit_to("main", "room0:line", Line { run, line: None });
    });
    Ok(true)
}

/// Closing its input asks it to go. A thread waits for that, and after a while insists.
fn end(mut child: Child, pipe: Sender<String>) {
    drop(pipe);
    std::thread::spawn(move || {
        for _ in 0..50 {
            if !matches!(child.try_wait(), Ok(None)) {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        let _ = child.kill();
        let _ = child.wait();
    });
}

#[tauri::command]
pub fn room0_send(state: State<Room0>, run: u32, line: String) -> Result<(), String> {
    let held = state.0.lock().map_err(|e| e.to_string())?;
    let Some((_, _, pipe)) = held.as_ref().filter(|(r, ..)| *r == run) else { return Ok(()) };
    // One message is one line, whatever is in it.
    pipe.send(line.replace(['\n', '\r'], " ")).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn room0_stop(state: State<Room0>, run: u32) {
    if let Ok(mut held) = state.0.lock() {
        if let Some((_, child, pipe)) = held.take_if(|(r, ..)| *r == run) {
            end(child, pipe);
        }
    }
}
