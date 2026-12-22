//! Config folders: how a path is read, written and compared.

use std::path::{Component, Path, PathBuf};

/// The user's home directory, which `~` stands for.
#[derive(Debug, Clone)]
pub struct Home(PathBuf);

impl Home {
    pub fn new(dir: impl Into<PathBuf>) -> Self {
        Home(normalize(&dir.into()))
    }

    pub fn path(&self) -> &Path {
        &self.0
    }

    /// The absolute folder `raw` names, with `~` expanded and `.`, `..` and trailing slashes
    /// resolved. `None` when it is relative.
    pub fn expand(&self, raw: &str) -> Option<PathBuf> {
        let path = match raw.strip_prefix('~') {
            Some("") => self.0.clone(),
            Some(rest) => self.0.join(rest.strip_prefix('/')?),
            None => PathBuf::from(raw),
        };
        path.is_absolute().then(|| normalize(&path))
    }

    /// `path` for display, with the home directory shortened to `~`.
    pub fn shorten(&self, path: &Path) -> String {
        match path.strip_prefix(&self.0) {
            Ok(rest) if rest.as_os_str().is_empty() => "~".into(),
            Ok(rest) => format!("~/{}", rest.display()),
            Err(_) => path.display().to_string(),
        }
    }

    /// `path` as one shell word.
    pub fn shell_word(&self, path: &Path) -> String {
        let short = self.shorten(path);
        let plain = |c: char| c.is_ascii_alphanumeric() || "~/._-+@%".contains(c);
        if short.chars().all(plain) {
            return short;
        }
        quote(&path.display().to_string())
    }
}

/// `text` in single quotes for a POSIX shell.
pub fn quote(text: &str) -> String {
    format!("'{}'", text.replace('\'', r"'\''"))
}

/// Resolve `.` and `..` by text alone, leaving symlinks in place: Claude Code names its Keychain
/// entry after the path as given, not after what it points to.
pub fn normalize(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for part in path.components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other),
        }
    }
    out
}

/// Whether two paths are the same folder, through symlinks and letter case where the disk says so.
pub fn same_folder(a: &Path, b: &Path) -> bool {
    a == b || matches!((identity(a), identity(b)), (Some(x), Some(y)) if x == y)
}

#[cfg(unix)]
fn identity(path: &Path) -> Option<(u64, u64)> {
    use std::os::unix::fs::MetadataExt;
    let meta = std::fs::metadata(path).ok()?;
    Some((meta.dev(), meta.ino()))
}

#[cfg(not(unix))]
fn identity(path: &Path) -> Option<PathBuf> {
    std::fs::canonicalize(path).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expands_and_shortens() {
        let home = Home::new("/home/me/");
        assert_eq!(home.expand("~").unwrap(), Path::new("/home/me"));
        assert_eq!(home.expand("~/.x/").unwrap(), Path::new("/home/me/.x"));
        assert_eq!(home.expand("/a/./b/../c").unwrap(), Path::new("/a/c"));
        assert_eq!(home.expand("rel"), None);
        assert_eq!(home.expand("~other/x"), None);
        assert_eq!(home.expand(""), None);
        assert_eq!(home.shorten(Path::new("/home/me/.x")), "~/.x");
        assert_eq!(home.shorten(Path::new("/home/meow")), "/home/meow");
    }

    #[test]
    fn a_folder_with_a_space_is_quoted_for_the_shell() {
        let home = Home::new("/home/me");
        assert_eq!(home.shell_word(Path::new("/home/me/.x")), "~/.x");
        assert_eq!(home.shell_word(Path::new("/home/me/a b")), "'/home/me/a b'");
        assert_eq!(quote("it's"), r"'it'\''s'");
    }
}
