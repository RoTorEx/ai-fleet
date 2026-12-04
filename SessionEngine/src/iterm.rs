use anyhow::{Result, bail};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::{collections::HashMap, ffi::CStr};

#[cfg(target_os = "macos")]
#[path = "iterm_api.rs"]
pub mod screen;

#[cfg(not(target_os = "macos"))]
pub mod screen {
    #[derive(Default)]
    pub struct Reader;

    impl Reader {
        pub fn sample(&mut self, _: &[&super::Pane]) -> super::ScreenBatch {
            super::ScreenBatch::default()
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Pane {
    pub id: String,
    pub tty: String,
    pub root_pid: u32,
    pub window_id: i64,
    pub window: String,
    /// The user named this window; otherwise its title only mirrors the active session.
    #[serde(default)]
    pub window_named: bool,
    pub tab: String,
    pub tab_index: usize,
    pub pane_index: usize,
    pub name: String,
}

#[derive(Default)]
pub struct ScreenBatch {
    pub texts: HashMap<String, String>,
    pub titles: HashMap<String, String>,
    pub missing: bool,
    pub warning: Option<&'static str>,
}

#[derive(Clone, Copy, Deserialize, Serialize)]
pub struct PaneCursor {
    window: usize,
    tab: usize,
    pane: usize,
}

#[derive(Deserialize)]
pub struct PanePage {
    pub panes: Vec<Pane>,
    pub next: Option<PaneCursor>,
    pub incomplete: bool,
}

#[cfg(target_os = "macos")]
fn call<T: DeserializeOwned>(operation: &CStr, arguments: &impl Serialize) -> Result<T> {
    use std::ffi::{CString, c_char};
    unsafe extern "C" {
        fn fleet_iterm_call(operation: *const c_char, arguments: *const c_char) -> *mut c_char;
    }

    #[derive(Deserialize)]
    struct Response<T> {
        value: Option<T>,
        error: Option<String>,
    }

    let arguments = CString::new(serde_json::to_vec(arguments)?)?;
    // The native bridge consumes these two terminated strings during the call
    // and returns a newly allocated, terminated JSON response.
    let output = unsafe { fleet_iterm_call(operation.as_ptr(), arguments.as_ptr()) };
    if output.is_null() {
        bail!("No response from the native iTerm2 bridge");
    }
    let response: serde_json::Result<Response<T>> =
        serde_json::from_slice(unsafe { CStr::from_ptr(output) }.to_bytes());
    unsafe { libc::free(output.cast()) };
    let response = response?;
    if let Some(value) = response.value {
        return Ok(value);
    }
    bail!(
        "{}",
        response.error.as_deref().unwrap_or("iTerm2 request failed")
    );
}

#[cfg(not(target_os = "macos"))]
fn call<T: DeserializeOwned>(_: &CStr, _: &impl Serialize) -> Result<T> {
    bail!("iTerm2 discovery requires macOS");
}

pub fn panes(devices: &[u32], cursor: Option<PaneCursor>) -> Result<PanePage> {
    #[derive(Serialize)]
    struct Input<'a> {
        devices: &'a [u32],
        #[serde(skip_serializing_if = "Option::is_none")]
        cursor: Option<PaneCursor>,
    }
    call(c"list", &Input { devices, cursor })
}

#[cfg(target_os = "macos")]
#[derive(Deserialize)]
pub struct ApiEndpoint {
    pub pid: i32,
    pub socket: std::path::PathBuf,
}

#[cfg(target_os = "macos")]
pub fn api_endpoint() -> Result<ApiEndpoint> {
    call(c"api_endpoint", &())
}

#[cfg(target_os = "macos")]
pub fn api_cookie(pid: i32) -> Result<String> {
    call(c"api_cookie", &pid)
}

pub fn focused() -> Option<String> {
    #[derive(Deserialize)]
    struct Focus {
        id: Option<String>,
    }
    call::<Focus>(c"focus", &()).ok()?.id
}

/// Selects the pane and returns its window number (the macOS CGWindowID). With `background`
/// the pane only has to be current in its own window: the caller fronts that window itself.
/// Otherwise it must also be iTerm2's current window, so a jump never reports success while the
/// window stays behind another one.
pub fn jump(pane: &Pane, background: bool) -> Result<u32> {
    #[derive(Serialize)]
    struct Input<'a> {
        #[serde(flatten)]
        pane: &'a Pane,
        background: bool,
    }
    match call::<u32>(c"jump", &Input { pane, background })? {
        0 => bail!("Selected pane could not be confirmed"),
        window => Ok(window),
    }
}
