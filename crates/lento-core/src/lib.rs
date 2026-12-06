use std::{
    ffi::{CStr, CString, c_char},
    panic::{AssertUnwindSafe, catch_unwind},
    path::PathBuf,
    time::Duration,
};

use chime_voice::{
    DEFAULT_IDLE_EXIT_SECS, StartSessionRequest, VoiceCoordinator, VoiceOutputStyle,
    run_stdio_worker,
};

mod rewrite;

#[derive(Debug, Default)]
pub struct LentoVoice {
    coordinator: VoiceCoordinator,
}

fn to_c_string(text: &str) -> *mut c_char {
    CString::new(text.replace('\0', "")).map_or(std::ptr::null_mut(), CString::into_raw)
}

unsafe fn read_str(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    let text = unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    if text.is_empty() { None } else { Some(text) }
}

fn guard<T>(fallback: T, body: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(body)).unwrap_or(fallback)
}

unsafe fn with_coordinator<T>(
    voice: *mut LentoVoice,
    fallback: T,
    body: impl FnOnce(&VoiceCoordinator) -> T,
) -> T {
    if voice.is_null() {
        return fallback;
    }
    let handle = unsafe { &*voice };
    catch_unwind(AssertUnwindSafe(|| body(&handle.coordinator))).unwrap_or(fallback)
}

#[unsafe(no_mangle)]
pub extern "C" fn lento_worker_main(idle_timeout_secs: u64) -> i32 {
    let secs = if idle_timeout_secs == 0 {
        DEFAULT_IDLE_EXIT_SECS
    } else {
        idle_timeout_secs
    };
    match catch_unwind(|| run_stdio_worker(Duration::from_secs(secs))) {
        Ok(Ok(())) => 0,
        Ok(Err(_)) | Err(_) => 1,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn lento_rewrite_worker_main(idle_timeout_secs: u64) -> i32 {
    let secs = if idle_timeout_secs == 0 {
        DEFAULT_IDLE_EXIT_SECS
    } else {
        idle_timeout_secs
    };
    catch_unwind(|| rewrite::run(Duration::from_secs(secs))).unwrap_or(1)
}

#[unsafe(no_mangle)]
pub extern "C" fn lento_voice_new() -> *mut LentoVoice {
    guard(std::ptr::null_mut(), || {
        Box::into_raw(Box::new(LentoVoice::default()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_free(voice: *mut LentoVoice) {
    if voice.is_null() {
        return;
    }
    guard((), || unsafe { drop(Box::from_raw(voice)) });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_start(
    voice: *mut LentoVoice,
    executable_path: *const c_char,
    model_dir: *const c_char,
    prompt: *const c_char,
    live_preview: bool,
    max_record_secs: u64,
    output_style: *const c_char,
) -> *mut c_char {
    if voice.is_null() {
        return to_c_string("voice handle is null");
    }
    let (executable, model) = unsafe { (read_str(executable_path), read_str(model_dir)) };
    let (Some(executable), Some(model)) = (executable, model) else {
        return to_c_string("missing executable path or model directory");
    };
    let system_prompt = unsafe { read_str(prompt) }.unwrap_or_default();
    let style = unsafe { read_str(output_style) }
        .map_or(VoiceOutputStyle::LightClean, |s| {
            VoiceOutputStyle::from_config_str(&s)
        });
    unsafe {
        with_coordinator(voice, to_c_string("voice engine panicked"), |coordinator| {
            match coordinator.start_session(StartSessionRequest {
                executable_path: PathBuf::from(executable),
                model_dir: PathBuf::from(model),
                system_prompt,
                prev_commit: String::new(),
                live_preview,
                max_record_secs,
                output_style: style,
            }) {
                Ok(()) => std::ptr::null_mut(),
                Err(err) => to_c_string(&err.to_string()),
            }
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_push_pcm(
    voice: *mut LentoVoice,
    samples: *const f32,
    len: usize,
) {
    if samples.is_null() || len == 0 {
        return;
    }
    unsafe {
        with_coordinator(voice, (), |coordinator| {
            coordinator.push_pcm(std::slice::from_raw_parts(samples, len));
        });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_stop(voice: *mut LentoVoice) {
    unsafe { with_coordinator(voice, (), VoiceCoordinator::stop) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_cancel(voice: *mut LentoVoice) {
    unsafe { with_coordinator(voice, (), VoiceCoordinator::cancel) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_end(voice: *mut LentoVoice) {
    unsafe { with_coordinator(voice, (), VoiceCoordinator::end) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_shutdown(voice: *mut LentoVoice) {
    unsafe { with_coordinator(voice, (), VoiceCoordinator::shutdown_worker) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_voice_snapshot(voice: *mut LentoVoice) -> *mut c_char {
    unsafe {
        with_coordinator(voice, std::ptr::null_mut(), |coordinator| {
            serde_json::to_string(&coordinator.take_snapshot())
                .map_or(std::ptr::null_mut(), |json| to_c_string(&json))
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lento_string_free(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    unsafe { drop(CString::from_raw(ptr)) };
}
