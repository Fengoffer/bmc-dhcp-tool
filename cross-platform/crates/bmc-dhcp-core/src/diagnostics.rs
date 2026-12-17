use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiagnosticLine {
    pub key: String,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiagnosticsReport {
    pub tool_name: String,
    pub version: String,
    pub generated_at: DateTime<Utc>,
    pub lines: Vec<DiagnosticLine>,
}

impl DiagnosticsReport {
    pub fn new(tool_name: impl Into<String>, version: impl Into<String>) -> Self {
        Self {
            tool_name: tool_name.into(),
            version: version.into(),
            generated_at: Utc::now(),
            lines: Vec::new(),
        }
    }

    pub fn with_line(mut self, key: impl Into<String>, value: impl Into<String>) -> Self {
        self.lines.push(DiagnosticLine {
            key: key.into(),
            value: value.into(),
        });
        self
    }

    pub fn to_markdown(&self) -> String {
        let mut output = String::new();
        output.push_str(&format!("# {} 诊断报告\n\n", self.tool_name));
        output.push_str(&format!("- 版本：{}\n", self.version));
        output.push_str(&format!(
            "- 生成时间：{}\n\n",
            self.generated_at.to_rfc3339()
        ));
        output.push_str("| 项目 | 值 |\n");
        output.push_str("| --- | --- |\n");
        for line in &self.lines {
            output.push_str(&format!("| {} | {} |\n", line.key, line.value));
        }
        output
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_diagnostics_markdown() {
        let report = DiagnosticsReport::new("bmc-dhcp", "phase1")
            .with_line("接口", "eth0")
            .with_line("地址池", "192.168.8.50-192.168.8.254");
        let markdown = report.to_markdown();
        assert!(markdown.contains("# bmc-dhcp 诊断报告"));
        assert!(markdown.contains("| 接口 | eth0 |"));
    }
}
