use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use verdeflow_agent::{run_http_load, HttpLoad};

/// A keep-alive HTTP server: answers every request on a connection, counting
/// connections and requests. `/chunked` answers chunked, `/missing` 404, the
/// rest with Content-Length.
fn spawn_server() -> (u16, Arc<AtomicUsize>, Arc<AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let connections = Arc::new(AtomicUsize::new(0));
    let requests = Arc::new(AtomicUsize::new(0));
    let (c, r) = (connections.clone(), requests.clone());
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { break };
            c.fetch_add(1, Ordering::SeqCst);
            let r = r.clone();
            thread::spawn(move || {
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut writer = stream;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 {
                        return;
                    }
                    let path = line.split_whitespace().nth(1).unwrap_or("/").to_string();
                    loop {
                        let mut header = String::new();
                        if reader.read_line(&mut header).unwrap_or(0) == 0 {
                            return;
                        }
                        if header == "\r\n" {
                            break;
                        }
                    }
                    r.fetch_add(1, Ordering::SeqCst);
                    let response = match path.as_str() {
                        "/api/chunked" => "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n[1,2\r\n2\r\n,3\r\n1\r\n]\r\n0\r\n\r\n".to_string(),
                        "/api/missing" => "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\n\r\nnot found".to_string(),
                        _ => "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n[]".to_string(),
                    };
                    if writer.write_all(response.as_bytes()).is_err() {
                        return;
                    }
                }
            });
        }
    });
    (port, connections, requests)
}

#[test]
fn load_reuses_one_connection_per_worker_and_reads_both_framings() {
    let (port, connections, requests) = spawn_server();
    let paths = vec!["owners".to_string(), "chunked".to_string()];
    let load = HttpLoad::from_url(&format!("http://127.0.0.1:{port}/api"), &paths, 3).unwrap();
    assert_eq!(load.paths, vec!["/api/owners", "/api/chunked"]);

    let stats = run_http_load(&load, Duration::from_millis(300));

    assert!(
        stats.requests > 20,
        "closed-loop load sends many requests: {stats:?}"
    );
    assert_eq!(stats.ok, stats.requests, "every response parsed as 2xx");
    assert_eq!(stats.transport_errors, 0);
    assert_eq!(
        connections.load(Ordering::SeqCst),
        3,
        "keep-alive: one connection per worker"
    );
    assert_eq!(requests.load(Ordering::SeqCst) as u64, stats.requests);
    assert!(stats.percentile(50.0).unwrap() <= stats.percentile(99.0).unwrap());

    let json = stats.to_json(&load);
    assert!(json.starts_with("{\"kind\":\"http_load\""));
    assert!(json.contains(&format!("\"requests\":{}", stats.requests)));
    assert!(json.contains("\"concurrency\":3"));
}

#[test]
fn non_2xx_responses_and_a_down_target_are_counted_not_fatal() {
    let (port, _, _) = spawn_server();
    let load = HttpLoad::from_url(
        &format!("http://127.0.0.1:{port}/api"),
        &["missing".to_string()],
        1,
    )
    .unwrap();
    let stats = run_http_load(&load, Duration::from_millis(100));
    assert!(stats.http_errors > 0 && stats.ok == 0);

    // Nothing listens on this port: transport errors, no panic.
    let closed = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let down = HttpLoad::from_url(&format!("http://127.0.0.1:{closed}"), &[], 1).unwrap();
    let stats = run_http_load(&down, Duration::from_millis(120));
    assert!(stats.transport_errors > 0);
    assert_eq!(stats.ok, 0);
    assert_eq!(stats.percentile(50.0), None);
    assert!(stats.to_json(&down).contains("\"p50\":null"));
}

#[test]
fn urls_are_parsed_strictly() {
    let load = HttpLoad::from_url(
        "http://localhost:9966/petclinic/",
        &["/api/vets".to_string()],
        0,
    )
    .unwrap();
    assert_eq!(
        (load.host.as_str(), load.port, load.concurrency),
        ("localhost", 9966, 1)
    );
    assert_eq!(load.paths, vec!["/petclinic/api/vets"]);
    assert!(HttpLoad::from_url("https://example.test", &[], 1).is_err());
    assert_eq!(HttpLoad::from_url("http://host", &[], 1).unwrap().port, 80);
}
