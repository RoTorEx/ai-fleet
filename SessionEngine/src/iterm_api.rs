//! Read-only subset of the iTerm2 API at proto/api.proto (v3.7.9).
//! Use a single local connection to query a bounded tail at its source.
use crate::iterm::{self, Pane, ScreenBatch};
use anyhow::{Context, Result, bail};
use prost::Message as _;
use std::{
    collections::{HashMap, HashSet},
    io,
    os::{fd::AsRawFd, unix::net::UnixStream},
    time::{Duration, Instant},
};
use tungstenite::{
    Message, WebSocket,
    client::{IntoClientRequest, client_with_config},
    http::{HeaderValue, header},
    protocol::WebSocketConfig,
};

const TAIL_LINES: i32 = 24;
const TEXT_BYTES: usize = 8192;
const FRAME_BYTES: usize = 512 * 1024;
const MAX_SCREENS: usize = 48;
const BATCH_BUDGET: Duration = Duration::from_secs(2);
const REQUEST_BUDGET: Duration = Duration::from_millis(450);
const RECONNECT: Duration = Duration::from_secs(15);
const UNAVAILABLE: &str =
    "iTerm2 activity unavailable. Enable the Python API in iTerm2 and allow Fleet automation.";
const TIMEOUT: &str = "iTerm2 activity delayed. Fleet will retry.";

#[derive(Default)]
pub struct Reader {
    connection: Option<Connection>,
    retry_at: Option<Instant>,
    attempts: HashMap<String, Instant>,
}

impl Reader {
    pub fn sample(&mut self, panes: &[&Pane]) -> ScreenBatch {
        let now = Instant::now();
        if panes.is_empty() {
            *self = Self::default();
            return ScreenBatch::default();
        }
        let tracked: HashSet<_> = panes.iter().map(|pane| pane.id.as_str()).collect();
        self.attempts.retain(|id, _| tracked.contains(id.as_str()));

        if self.connection.is_none() {
            if self.retry_at.is_some_and(|retry| now < retry) {
                return ScreenBatch {
                    warning: Some(UNAVAILABLE),
                    ..ScreenBatch::default()
                };
            }
            match Connection::open() {
                Ok(connection) => {
                    self.connection = Some(connection);
                    self.retry_at = None;
                }
                Err(error) => {
                    if cfg!(debug_assertions) {
                        eprintln!("iTerm2 API connection: {error:#}");
                    }
                    self.retry_at = Some(Instant::now() + RECONNECT);
                    return ScreenBatch {
                        warning: Some(UNAVAILABLE),
                        ..ScreenBatch::default()
                    };
                }
            }
        }

        let deadline = Instant::now() + BATCH_BUDGET;
        let mut batch = ScreenBatch::default();
        if let Err(error) = self.read_batch(panes, &tracked, deadline, &mut batch) {
            if cfg!(debug_assertions) {
                eprintln!("iTerm2 API sample: {error:#}");
            }
            self.connection = None;
            batch.warning = Some(TIMEOUT);
        }
        batch
    }

    fn read_batch(
        &mut self,
        panes: &[&Pane],
        tracked: &HashSet<&str>,
        deadline: Instant,
        batch: &mut ScreenBatch,
    ) -> Result<()> {
        let connection = self.connection.as_mut().expect("Connected before reading");
        let reply = connection.request(
            Request {
                list: Some(Empty {}),
                ..Request::default()
            },
            deadline,
        )?;
        batch.titles = reply
            .list
            .context("iTerm2 session list missing")?
            .titles(tracked);
        let mut ordered = panes.to_vec();
        ordered.sort_by_key(|pane| self.attempts.get(&pane.id).copied());
        for pane in ordered.into_iter().take(MAX_SCREENS) {
            if Instant::now() >= deadline {
                break;
            }
            // A failed pane goes to the back of the queue as well.
            self.attempts.insert(pane.id.clone(), Instant::now());
            let reply = connection.request(
                Request {
                    buffer: Some(BufferRequest::tail(&pane.id)),
                    ..Request::default()
                },
                deadline,
            )?;
            if let Some(buffer) = reply.buffer {
                match buffer.status.unwrap_or(0) {
                    0 => {
                        batch.texts.insert(pane.id.clone(), buffer.text());
                    }
                    1 => batch.missing = true,
                    _ => batch.warning = Some(TIMEOUT),
                }
            }
        }
        Ok(())
    }
}

struct Connection {
    socket: WebSocket<UnixStream>,
    request_id: i64,
}

impl Connection {
    fn open() -> Result<Self> {
        let endpoint = iterm::api_endpoint()?;
        let stream =
            UnixStream::connect(&endpoint.socket).context("iTerm2 local socket unavailable")?;
        if peer_pid(&stream)? != endpoint.pid {
            bail!("The local socket does not belong to the running iTerm2");
        }
        let auth = iterm::api_cookie(endpoint.pid)?;
        let (cookie, key) = auth
            .split_once(' ')
            .context("Invalid iTerm2 authorization")?;
        let mut request = "ws://localhost/".into_client_request()?;
        let headers = request.headers_mut();
        headers.insert(header::ORIGIN, HeaderValue::from_static("ws://localhost/"));
        headers.insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            HeaderValue::from_static("api.iterm2.com"),
        );
        headers.insert(
            "x-iterm2-library-version",
            HeaderValue::from_static("rust 1.0"),
        );
        headers.insert("x-iterm2-disable-auth-ui", HeaderValue::from_static("true"));
        headers.insert(
            "x-iterm2-advisory-name",
            HeaderValue::from_static("AI Fleet"),
        );
        headers.insert("x-iterm2-cookie", HeaderValue::from_str(cookie)?);
        headers.insert("x-iterm2-key", HeaderValue::from_str(key)?);
        // Screen updates can accumulate faster than a background poll can drain them.
        // Keep this connection request-driven so idle periods create no event backlog.
        Self::handshake(stream, request)
    }

    fn handshake(
        stream: UnixStream,
        request: tungstenite::handshake::client::Request,
    ) -> Result<Self> {
        stream.set_read_timeout(Some(REQUEST_BUDGET))?;
        stream.set_write_timeout(Some(REQUEST_BUDGET))?;
        let config = WebSocketConfig::default()
            .read_buffer_size(8192)
            .write_buffer_size(0)
            .max_message_size(Some(FRAME_BYTES))
            .max_frame_size(Some(FRAME_BYTES));
        // Handshake errors may carry headers. Report a fixed error here.
        let (socket, _) = client_with_config(request, stream, Some(config)).map_err(|error| {
            if let tungstenite::HandshakeError::Failure(tungstenite::Error::Http(response)) = error
            {
                anyhow::anyhow!("iTerm2 API handshake returned HTTP {}", response.status())
            } else {
                anyhow::anyhow!("iTerm2 did not accept the local API connection")
            }
        })?;
        Ok(Self {
            socket,
            request_id: 0,
        })
    }

    fn request(&mut self, mut request: Request, deadline: Instant) -> Result<Reply> {
        self.request_id += 1;
        request.id = self.request_id;
        let deadline = deadline.min(Instant::now() + REQUEST_BUDGET);
        self.socket
            .get_mut()
            .set_write_timeout(Some(remaining(deadline)?))?;
        self.socket
            .send(Message::Binary(request.encode_to_vec().into()))?;
        loop {
            self.socket
                .get_mut()
                .set_read_timeout(Some(remaining(deadline)?))?;
            match self.socket.read()? {
                Message::Binary(bytes) => {
                    let reply = Reply::decode(bytes)?;
                    if reply.id == Some(self.request_id) {
                        return Ok(reply);
                    }
                }
                Message::Close(_) => bail!("iTerm2 closed the local API connection"),
                _ => {}
            }
        }
    }
}

fn remaining(deadline: Instant) -> Result<Duration> {
    deadline
        .checked_duration_since(Instant::now())
        .filter(|d| !d.is_zero())
        .context("iTerm2 request deadline expired")
}

fn peer_pid(stream: &UnixStream) -> io::Result<i32> {
    let mut pid: libc::pid_t = 0;
    let mut len = size_of::<libc::pid_t>() as libc::socklen_t;
    // The kernel supplies the peer PID before any authorization is sent.
    let status = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_LOCAL,
            libc::LOCAL_PEERPID,
            (&mut pid as *mut libc::pid_t).cast(),
            &mut len,
        )
    };
    if status != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(pid)
}

#[derive(prost::Message)]
struct Request {
    #[prost(int64, tag = "1")]
    id: i64,
    #[prost(message, optional, tag = "100")]
    buffer: Option<BufferRequest>,
    #[prost(message, optional, tag = "106")]
    list: Option<Empty>,
}

#[derive(prost::Message)]
struct Reply {
    #[prost(int64, optional, tag = "1")]
    id: Option<i64>,
    #[prost(message, optional, tag = "100")]
    buffer: Option<BufferReply>,
    #[prost(message, optional, tag = "106")]
    list: Option<SessionList>,
}

#[derive(prost::Message)]
struct Empty {}

#[derive(prost::Message)]
struct BufferRequest {
    #[prost(string, tag = "1")]
    session: String,
    #[prost(message, optional, tag = "2")]
    range: Option<LineRange>,
}

impl BufferRequest {
    fn tail(id: &str) -> Self {
        Self {
            session: id.to_owned(),
            range: Some(LineRange {
                trailing_lines: TAIL_LINES,
            }),
        }
    }
}

#[derive(prost::Message)]
struct LineRange {
    #[prost(int32, tag = "2")]
    trailing_lines: i32,
}

#[derive(prost::Message)]
struct BufferReply {
    #[prost(int32, optional, tag = "1")]
    status: Option<i32>,
    #[prost(message, repeated, tag = "3")]
    lines: Vec<ScreenLine>,
}

impl BufferReply {
    fn text(self) -> String {
        let first = self.lines.len().saturating_sub(TAIL_LINES as usize);
        let mut text = String::new();
        for line in self.lines.into_iter().skip(first) {
            text.push_str(&line.text);
            if line.continuation != Some(2) {
                text.push('\n');
            }
        }
        let mut start = text.len().saturating_sub(TEXT_BYTES);
        while !text.is_char_boundary(start) {
            start += 1;
        }
        text.drain(..start);
        text
    }
}

#[derive(prost::Message)]
struct ScreenLine {
    #[prost(string, tag = "1")]
    text: String,
    #[prost(int32, optional, tag = "3")]
    continuation: Option<i32>,
}

#[derive(prost::Message)]
struct SessionList {
    #[prost(message, repeated, tag = "1")]
    windows: Vec<Window>,
}

impl SessionList {
    fn titles(self, tracked: &HashSet<&str>) -> HashMap<String, String> {
        let mut titles = HashMap::new();
        for tab in self.windows.into_iter().flat_map(|window| window.tabs) {
            let mut trees = tab.root.into_iter().collect::<Vec<_>>();
            let mut entries = tab.minimized;
            entries.extend(tab.floating.into_iter().filter_map(|pane| pane.session));
            while let Some(node) = trees.pop() {
                for link in node.links {
                    trees.extend(link.node);
                    entries.extend(link.session);
                }
            }
            for entry in entries {
                if tracked.contains(entry.id.as_str()) {
                    titles.insert(entry.id, entry.title);
                }
            }
        }
        titles
    }
}

#[derive(prost::Message)]
struct Window {
    #[prost(message, repeated, tag = "1")]
    tabs: Vec<Tab>,
}

#[derive(prost::Message)]
struct Tab {
    #[prost(message, optional, tag = "3")]
    root: Option<SplitNode>,
    #[prost(message, repeated, tag = "6")]
    minimized: Vec<SessionSummary>,
    #[prost(message, repeated, tag = "12")]
    floating: Vec<FloatingPane>,
}

#[derive(prost::Message)]
struct FloatingPane {
    #[prost(message, optional, tag = "1")]
    session: Option<SessionSummary>,
}

#[derive(prost::Message)]
struct SplitNode {
    #[prost(message, repeated, tag = "2")]
    links: Vec<SplitLink>,
}

#[derive(prost::Message)]
struct SplitLink {
    #[prost(message, optional, tag = "1")]
    session: Option<SessionSummary>,
    #[prost(message, optional, tag = "2")]
    node: Option<SplitNode>,
}

#[derive(prost::Message)]
struct SessionSummary {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(string, tag = "4")]
    title: String,
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;
    use tungstenite::protocol::Role;

    fn pane(id: &str) -> Pane {
        Pane {
            id: id.into(),
            tty: String::new(),
            root_pid: 1,
            window_id: 1,
            window: String::new(),
            window_named: false,
            tab: String::new(),
            tab_index: 0,
            pane_index: 0,
            name: String::new(),
        }
    }

    fn serve(socket: &mut WebSocket<UnixStream>, expected_pane: Option<&str>) {
        let message = socket.read().expect("Expected a bounded API request");
        let request = Request::decode(message.into_data()).unwrap();
        let mut reply = Reply {
            id: Some(request.id),
            ..Reply::default()
        };
        if let Some(id) = expected_pane {
            let buffer = request.buffer.expect("Expected a buffer request");
            assert_eq!(buffer.session, id);
            assert_eq!(buffer.range.unwrap().trailing_lines, 24);
            reply.buffer = Some(BufferReply {
                status: Some(0),
                lines: vec![ScreenLine {
                    text: id.into(),
                    continuation: None,
                }],
            });
        } else {
            assert!(request.list.is_some());
            reply.list = Some(SessionList::default());
        }
        socket
            .send(Message::Binary(reply.encode_to_vec().into()))
            .unwrap();
    }

    #[test]
    fn reuses_the_socket_and_serves_skipped_panes_first() {
        let (client, server) = UnixStream::pair().unwrap();
        server
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let server = thread::spawn(move || {
            let mut socket = WebSocket::from_raw_socket(server, Role::Server, None);
            serve(&mut socket, None);
            for index in 0..MAX_SCREENS {
                serve(&mut socket, Some(&index.to_string()));
            }
            serve(&mut socket, None);
            for index in (MAX_SCREENS..MAX_SCREENS + 2).chain(0..MAX_SCREENS - 2) {
                serve(&mut socket, Some(&index.to_string()));
            }
        });
        let mut reader = Reader {
            connection: Some(Connection {
                socket: WebSocket::from_raw_socket(client, Role::Client, None),
                request_id: 0,
            }),
            ..Reader::default()
        };
        let panes: Vec<_> = (0..MAX_SCREENS + 2).map(|i| pane(&i.to_string())).collect();
        let panes: Vec<_> = panes.iter().collect();
        let initial = reader.sample(&panes);
        assert_eq!(initial.texts.len(), MAX_SCREENS);
        assert!(!initial.texts.contains_key(&MAX_SCREENS.to_string()));
        let next = reader.sample(&panes);
        assert_eq!(next.texts.len(), MAX_SCREENS);
        assert!(next.texts.contains_key(&MAX_SCREENS.to_string()));
        assert_eq!(next.warning, None);
        server.join().unwrap();
    }

    #[test]
    fn renders_wrapped_lines_and_caps_multibyte_text() {
        let reply = BufferReply {
            status: None,
            lines: vec![
                ScreenLine {
                    text: "left".into(),
                    continuation: Some(2),
                },
                ScreenLine {
                    text: "right".into(),
                    continuation: None,
                },
            ],
        };
        assert_eq!(reply.text(), "leftright\n");
        let long = BufferReply {
            status: None,
            lines: (0..30)
                .map(|_| ScreenLine {
                    text: "ż".repeat(4096),
                    continuation: None,
                })
                .collect(),
        }
        .text();
        assert!(long.len() <= TEXT_BYTES);
        assert!(long.ends_with("ż\n"));
    }
}
