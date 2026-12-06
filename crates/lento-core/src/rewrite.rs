use std::{
    collections::HashSet,
    io::{self, BufRead, Write},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, RecvTimeoutError},
    },
    thread,
    time::Duration,
};

use chime_rewrite::{Qwen3RewriteModel, RewriteError, SamplingConfig};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Command {
    Load {
        model_dir: String,
    },
    Rewrite(Request),
    Cancel {
        request_id: u64,
    },
    Shutdown,
}

#[derive(Deserialize)]
struct Request {
    request_id: u64,
    system: String,
    user: String,
    source: String,
    #[serde(default)]
    max_tokens: Option<usize>,
}

#[derive(Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Event<'a> {
    Ready { model_dir: &'a str },
    Delta { request_id: u64, text: &'a str },
    Done { request_id: u64, text: &'a str },
    Cancelled { request_id: u64 },
    Error { request_id: u64, message: &'a str },
}

enum Input {
    Command(Command),
    Invalid(String),
}

#[derive(Default)]
struct Signals {
    cancelled: Mutex<HashSet<u64>>,
    shutdown: AtomicBool,
}

impl Signals {
    fn cancel(&self, request_id: u64) {
        if let Ok(mut set) = self.cancelled.lock() {
            set.insert(request_id);
        }
    }

    fn is_cancelled(&self, request_id: u64) -> bool {
        self.shutdown.load(Ordering::Acquire)
            || self
                .cancelled
                .lock()
                .is_ok_and(|set| set.contains(&request_id))
    }

    fn forget(&self, request_id: u64) {
        if let Ok(mut set) = self.cancelled.lock() {
            set.remove(&request_id);
        }
    }
}

pub fn run(idle: Duration) -> i32 {
    let signals = Arc::new(Signals::default());
    let receiver = spawn_reader(Arc::clone(&signals));
    let stdout = io::stdout();
    let mut out = stdout.lock();
    let mut loaded: Option<(PathBuf, Qwen3RewriteModel)> = None;
    loop {
        let input = match receiver.recv_timeout(idle) {
            Ok(input) => input,
            Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => return 0,
        };
        let step = match input {
            Input::Invalid(message) => emit(
                &mut out,
                &Event::Error {
                    request_id: 0,
                    message: &message,
                },
            ),
            Input::Command(Command::Shutdown) => return 0,
            Input::Command(Command::Cancel { .. }) => Ok(()),
            Input::Command(Command::Load { model_dir }) => load(&mut out, &mut loaded, &model_dir),
            Input::Command(Command::Rewrite(request)) => {
                let model = loaded.as_ref().map(|(_, model)| model);
                let step = rewrite(&mut out, model, &signals, &request);
                signals.forget(request.request_id);
                step
            }
        };
        if step.is_err() {
            return 1;
        }
    }
}

fn spawn_reader(signals: Arc<Signals>) -> mpsc::Receiver<Input> {
    let (sender, receiver) = mpsc::channel();
    thread::spawn(move || {
        for line in io::stdin().lock().lines() {
            let Ok(line) = line else {
                break;
            };
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            let input = match serde_json::from_str::<Command>(line) {
                Ok(Command::Cancel { request_id }) => {
                    signals.cancel(request_id);
                    continue;
                }
                Ok(Command::Shutdown) => {
                    signals.shutdown.store(true, Ordering::Release);
                    Input::Command(Command::Shutdown)
                }
                Ok(command) => Input::Command(command),
                Err(err) => Input::Invalid(format!("invalid command: {err}")),
            };
            if sender.send(input).is_err() {
                return;
            }
        }
        signals.shutdown.store(true, Ordering::Release);
    });
    receiver
}

fn load(
    out: &mut impl Write,
    loaded: &mut Option<(PathBuf, Qwen3RewriteModel)>,
    model_dir: &str,
) -> io::Result<()> {
    let path = PathBuf::from(model_dir);
    if loaded.as_ref().is_some_and(|(current, _)| *current == path) {
        return emit(out, &Event::Ready { model_dir });
    }
    *loaded = None;
    match Qwen3RewriteModel::load(&path) {
        Ok(model) => {
            *loaded = Some((path, model));
            emit(out, &Event::Ready { model_dir })
        }
        Err(err) => emit(
            out,
            &Event::Error {
                request_id: 0,
                message: &err.to_string(),
            },
        ),
    }
}

fn rewrite(
    out: &mut impl Write,
    model: Option<&Qwen3RewriteModel>,
    signals: &Signals,
    request: &Request,
) -> io::Result<()> {
    let request_id = request.request_id;
    let Some(model) = model else {
        return emit(
            out,
            &Event::Error {
                request_id,
                message: "rewrite model is not loaded",
            },
        );
    };
    if signals.is_cancelled(request_id) {
        return emit(out, &Event::Cancelled { request_id });
    }
    let prompt = format!(
        "<|im_start|>system\n{}<|im_end|>\n<|im_start|>user\n{}<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n",
        request.system.trim(),
        request.user.trim()
    );
    let sampling = SamplingConfig {
        max_tokens: request.max_tokens,
        ..SamplingConfig::default()
    };
    let mut failure: Option<io::Error> = None;
    let result = model.generate_prompt_stream(&prompt, &request.source, &sampling, |delta| {
        if signals.is_cancelled(request_id) {
            return false;
        }
        if delta.is_empty() {
            return true;
        }
        match emit(&mut *out, &Event::Delta { request_id, text: delta }) {
            Ok(()) => true,
            Err(err) => {
                failure = Some(err);
                false
            }
        }
    });
    if let Some(err) = failure {
        return Err(err);
    }
    match result {
        Ok(done) => emit(
            out,
            &Event::Done {
                request_id,
                text: &done.final_text,
            },
        ),
        Err(RewriteError::Cancelled) => emit(out, &Event::Cancelled { request_id }),
        Err(err) => emit(
            out,
            &Event::Error {
                request_id,
                message: &err.to_string(),
            },
        ),
    }
}

fn emit(out: &mut impl Write, event: &Event) -> io::Result<()> {
    let mut line = serde_json::to_string(event).map_err(io::Error::other)?;
    line.push('\n');
    out.write_all(line.as_bytes())?;
    out.flush()
}
