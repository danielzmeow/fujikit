use fujikit_recipe::{Archive, LIMIT};
use std::io::{self, Read, Write};

fn main() -> io::Result<()> {
    let mut bytes = Vec::new();
    io::stdin().take(LIMIT as u64 + 1).read_to_end(&mut bytes)?;
    match Archive::decode(&bytes).and_then(|archive| archive.encode()) {
        Ok(data) => {
            let mut out = io::stdout().lock();
            out.write_all(b"archive\n")?;
            out.write_all(&data)?;
        }
        Err(_) => println!("reject"),
    }
    Ok(())
}
