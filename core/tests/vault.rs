//! A foreign file or `.sops.yaml` must not get the user's Vault token.
use open_sops_ui_core::App;
use serde_json::json;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::mpsc;

#[test]
fn vault_servers_are_only_contacted_when_allowed() {
    let root = std::env::temp_dir().join(format!("open-sops-ui-vault-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let demo = root.join("demo");
    std::fs::create_dir_all(&demo).unwrap();
    std::env::set_var("XDG_CONFIG_HOME", root.join("xdg"));
    std::env::set_var("AppData", root.join("xdg"));
    std::env::remove_var("SOPS_AGE_KEY_FILE");
    std::env::remove_var("SOPS_AGE_KEY");
    std::env::remove_var("SOPS_HC_VAULT_ALLOWLIST");
    std::env::set_var("VAULT_TOKEN", "test-token");

    // A stand-in Vault server that reports every request and refuses it.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let server = format!("http://{}", listener.local_addr().unwrap());
    let (seen, requests) = mpsc::channel();
    std::thread::spawn(move || {
        for mut stream in listener.incoming().flatten() {
            let mut buf = [0; 4096];
            let _ = stream.read(&mut buf);
            let _ = seen.send(());
            let _ = stream.write_all(
                b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            );
        }
    });

    let value = "ENC[AES256_GCM,data:AAAA,iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:str]";
    let file = demo.join("foreign.env");
    std::fs::write(
        &file,
        format!(
            "A={value}\n\
             sops_hc_vault__list_0__map_vault_address={server}\n\
             sops_hc_vault__list_0__map_engine_path=transit\n\
             sops_hc_vault__list_0__map_key_name=k\n\
             sops_hc_vault__list_0__map_enc=vault:v1:AAAA\n\
             sops_hc_vault__list_0__map_created_at=2026-01-01T00:00:00Z\n\
             sops_lastmodified=2026-01-01T00:00:00Z\n\
             sops_mac={value}\n\
             sops_version=3.13.3\n"
        ),
    )
    .unwrap();

    let mut app = App::new(Some(demo.clone()), vec![]);
    let state = app.handle("state", &json!({})).unwrap();
    if state["sops"]["path"].is_null() {
        eprintln!("sops not installed: skipping the Vault test");
        return;
    }

    assert!(app.handle("open", &json!({ "path": file })).is_err());
    assert!(
        requests.try_recv().is_err(),
        "the token left without consent"
    );

    // A server the user allows is still used.
    std::env::set_var("SOPS_HC_VAULT_ALLOWLIST", format!("{server}/"));
    assert!(app.handle("open", &json!({ "path": file })).is_err());
    assert!(
        requests.try_recv().is_ok(),
        "the allowed server wasn't asked"
    );

    let _ = std::fs::remove_dir_all(&root);
}
