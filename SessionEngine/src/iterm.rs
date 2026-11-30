use anyhow::{Result, bail};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::ffi::CStr;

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

#[derive(Deserialize)]
pub struct Observed {
    pub texts: Vec<Option<String>>,
    /// Pane titles read in the same pass as `texts`.
    #[serde(default)]
    pub titles: Vec<Option<String>>,
    pub focused: Option<String>,
    #[serde(default)]
    pub stalled: bool,
    #[serde(default)]
    pub missing: bool,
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

pub fn observe(panes: &[Pane]) -> Result<Observed> {
    if panes.is_empty() {
        return Ok(Observed {
            texts: vec![],
            titles: vec![],
            focused: None,
            stalled: false,
            missing: false,
        });
    }
    call(c"observe", &panes)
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
