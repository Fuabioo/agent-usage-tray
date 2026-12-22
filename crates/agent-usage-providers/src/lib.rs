//! Concrete agent usage providers and their registry.
//!
//! Adding an agent is a module implementing [`Provider`] and a line in [`all`].

mod creds;
mod http;

pub mod claude;
pub mod codex;

use agent_usage_core::{Home, Provider};

pub use claude::Claude;
pub use codex::Codex;

/// Every known provider, in the order untouched configs show them.
pub fn all(home: &Home) -> Vec<Box<dyn Provider>> {
    vec![
        Box::new(Claude::new(home, creds::read_keychain)),
        Box::new(Codex),
    ]
}

/// Lowercase hex SHA-256.
pub fn sha256_hex(bytes: &[u8]) -> String {
    let digest = ring::digest::digest(&ring::digest::SHA256, bytes);
    digest.as_ref().iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod testing {
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU32, Ordering};

    /// A folder of its own, removed when dropped.
    pub struct TempDir(PathBuf);

    impl TempDir {
        pub fn new() -> Self {
            static N: AtomicU32 = AtomicU32::new(0);
            let n = N.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!("au-providers-{}-{n}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            TempDir(dir)
        }

        pub fn path(&self) -> &Path {
            &self.0
        }

        pub fn write(&self, name: &str, contents: &str) {
            let path = self.0.join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, contents).unwrap();
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_registry_has_claude_and_codex() {
        let ids: Vec<_> = all(&Home::new("/home/me"))
            .iter()
            .map(|p| p.agent().id)
            .collect();
        assert_eq!(ids, ["claude", "codex"]);
    }
}
