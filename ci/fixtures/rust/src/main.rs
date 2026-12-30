// SPDX-License-Identifier: Apache-2.0

fn main() {
    println!("{}", version_line());
}

fn version_line() -> String {
    format!("{} {}", env!("CARGO_PKG_NAME"), env!("CARGO_PKG_VERSION"))
}

#[cfg(test)]
mod tests {
    #[test]
    fn version_line_names_the_package() {
        assert_eq!(super::version_line(), "fixture 0.1.0");
    }
}
