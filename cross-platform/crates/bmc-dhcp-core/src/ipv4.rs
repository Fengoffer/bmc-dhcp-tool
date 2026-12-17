use serde::de::Error as DeError;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::fmt;
use std::str::FromStr;
use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum Ipv4ParseError {
    #[error("IPv4 地址必须包含 4 段")]
    WrongSegmentCount,
    #[error("IPv4 地址段不是有效数字")]
    InvalidSegment,
}

#[derive(Debug, Copy, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Ipv4AddrExt(u32);

impl Ipv4AddrExt {
    pub const fn from_u32(value: u32) -> Self {
        Self(value)
    }

    pub const fn as_u32(self) -> u32 {
        self.0
    }

    pub fn octets(self) -> [u8; 4] {
        self.0.to_be_bytes()
    }

    pub fn network_address(self, mask: Self) -> Self {
        Self(self.0 & mask.0)
    }

    pub fn broadcast_address(self, mask: Self) -> Self {
        Self((self.0 & mask.0) | !mask.0)
    }

    pub fn is_same_subnet(self, other: Self, mask: Self) -> bool {
        self.network_address(mask) == other.network_address(mask)
    }

    pub fn checked_next(self) -> Option<Self> {
        self.0.checked_add(1).map(Self)
    }
}

impl From<[u8; 4]> for Ipv4AddrExt {
    fn from(value: [u8; 4]) -> Self {
        Self(u32::from_be_bytes(value))
    }
}

impl FromStr for Ipv4AddrExt {
    type Err = Ipv4ParseError;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        let parts: Vec<&str> = value.split('.').collect();
        if parts.len() != 4 {
            return Err(Ipv4ParseError::WrongSegmentCount);
        }

        let mut octets = [0_u8; 4];
        for (index, part) in parts.iter().enumerate() {
            if part.is_empty() {
                return Err(Ipv4ParseError::InvalidSegment);
            }
            octets[index] = part
                .parse::<u8>()
                .map_err(|_| Ipv4ParseError::InvalidSegment)?;
        }

        Ok(Self::from(octets))
    }
}

impl fmt::Display for Ipv4AddrExt {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let octets = self.octets();
        write!(
            formatter,
            "{}.{}.{}.{}",
            octets[0], octets[1], octets[2], octets[3]
        )
    }
}

impl Serialize for Ipv4AddrExt {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&self.to_string())
    }
}

impl<'de> Deserialize<'de> for Ipv4AddrExt {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let value = String::deserialize(deserializer)?;
        value.parse().map_err(D::Error::custom)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_and_formats_ipv4() {
        let ip: Ipv4AddrExt = "192.168.8.1".parse().unwrap();
        assert_eq!(ip.to_string(), "192.168.8.1");
        assert_eq!(ip.octets(), [192, 168, 8, 1]);
    }

    #[test]
    fn rejects_invalid_ipv4() {
        assert!("192.168.8".parse::<Ipv4AddrExt>().is_err());
        assert!("192.168.8.300".parse::<Ipv4AddrExt>().is_err());
    }

    #[test]
    fn calculates_subnet_boundaries() {
        let ip: Ipv4AddrExt = "192.168.8.1".parse().unwrap();
        let mask: Ipv4AddrExt = "255.255.255.0".parse().unwrap();
        assert_eq!(ip.network_address(mask).to_string(), "192.168.8.0");
        assert_eq!(ip.broadcast_address(mask).to_string(), "192.168.8.255");
        assert!(ip.is_same_subnet("192.168.8.50".parse().unwrap(), mask));
        assert!(!ip.is_same_subnet("192.168.9.50".parse().unwrap(), mask));
    }

    #[test]
    fn serializes_as_dotted_decimal() {
        let ip: Ipv4AddrExt = "192.168.8.1".parse().unwrap();
        assert_eq!(serde_json::to_string(&ip).unwrap(), "\"192.168.8.1\"");
        assert_eq!(
            serde_json::from_str::<Ipv4AddrExt>("\"192.168.8.1\"").unwrap(),
            ip
        );
    }
}
