use crate::config::DhcpConfig;
use crate::ipv4::Ipv4AddrExt;
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LeaseState {
    Offered,
    Acknowledged,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DhcpLease {
    pub client_mac_address: String,
    pub assigned_address: Ipv4AddrExt,
    pub assigned_at: DateTime<Utc>,
    pub expires_at: DateTime<Utc>,
    pub state: LeaseState,
    pub host_name: Option<String>,
    pub vendor_class_identifier: Option<String>,
}

#[derive(Debug, Clone)]
pub struct LeaseStore {
    config: DhcpConfig,
    leases_by_mac: BTreeMap<String, DhcpLease>,
    assigned_addresses: BTreeSet<Ipv4AddrExt>,
    next_address: Ipv4AddrExt,
}

impl LeaseStore {
    pub fn new(config: DhcpConfig) -> Self {
        Self {
            next_address: config.pool.start,
            config,
            leases_by_mac: BTreeMap::new(),
            assigned_addresses: BTreeSet::new(),
        }
    }

    pub fn assign(
        &mut self,
        client_mac_address: &str,
        host_name: Option<String>,
        vendor_class_identifier: Option<String>,
    ) -> Result<DhcpLease, LeaseError> {
        self.assign_with_state(
            client_mac_address,
            None,
            LeaseState::Offered,
            host_name,
            vendor_class_identifier,
        )
    }

    pub fn assign_requested(
        &mut self,
        client_mac_address: &str,
        requested_address: Ipv4AddrExt,
        host_name: Option<String>,
        vendor_class_identifier: Option<String>,
    ) -> Result<DhcpLease, LeaseError> {
        self.assign_with_state(
            client_mac_address,
            Some(requested_address),
            LeaseState::Acknowledged,
            host_name,
            vendor_class_identifier,
        )
    }

    fn assign_with_state(
        &mut self,
        client_mac_address: &str,
        requested_address: Option<Ipv4AddrExt>,
        state: LeaseState,
        host_name: Option<String>,
        vendor_class_identifier: Option<String>,
    ) -> Result<DhcpLease, LeaseError> {
        if let Some(existing) = self.leases_by_mac.get_mut(client_mac_address) {
            existing.state = state;
            if host_name.is_some() {
                existing.host_name = host_name;
            }
            if vendor_class_identifier.is_some() {
                existing.vendor_class_identifier = vendor_class_identifier;
            }
            return Ok(existing.clone());
        }

        let address = match requested_address {
            Some(address)
                if self.config.pool.contains(address)
                    && !self.assigned_addresses.contains(&address) =>
            {
                address
            }
            Some(address) if !self.config.pool.contains(address) => {
                return Err(LeaseError::RequestedAddressOutsidePool);
            }
            Some(_) => return Err(LeaseError::RequestedAddressAlreadyAssigned),
            None => self.next_available_address()?,
        };

        let now = Utc::now();
        let lease = DhcpLease {
            client_mac_address: client_mac_address.to_string(),
            assigned_address: address,
            assigned_at: now,
            expires_at: now + Duration::seconds(i64::from(self.config.lease_duration_seconds)),
            state,
            host_name,
            vendor_class_identifier,
        };
        self.assigned_addresses.insert(address);
        self.leases_by_mac
            .insert(client_mac_address.to_string(), lease.clone());
        if address == self.next_address {
            self.advance_next_address();
        }
        Ok(lease)
    }

    fn next_available_address(&mut self) -> Result<Ipv4AddrExt, LeaseError> {
        let mut candidate = self.next_address;
        loop {
            if !self.config.pool.contains(candidate) {
                return Err(LeaseError::PoolExhausted);
            }
            if !self.assigned_addresses.contains(&candidate) {
                return Ok(candidate);
            }
            candidate = candidate.checked_next().ok_or(LeaseError::PoolExhausted)?;
        }
    }

    fn advance_next_address(&mut self) {
        while self.config.pool.contains(self.next_address)
            && self.assigned_addresses.contains(&self.next_address)
        {
            match self.next_address.checked_next() {
                Some(next) => self.next_address = next,
                None => break,
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum LeaseError {
    #[error("地址池已用尽")]
    PoolExhausted,
    #[error("请求地址不在地址池内")]
    RequestedAddressOutsidePool,
    #[error("请求地址已分配给其它设备")]
    RequestedAddressAlreadyAssigned,
}

impl LeaseError {
    pub const fn code(&self) -> &'static str {
        match self {
            LeaseError::PoolExhausted => "pool_exhausted",
            LeaseError::RequestedAddressOutsidePool => "invalid_argument",
            LeaseError::RequestedAddressAlreadyAssigned => "address_in_use",
        }
    }
}

#[cfg(test)]
pub(crate) fn test_config() -> DhcpConfig {
    DhcpConfig::new(
        "eth0",
        "192.168.8.1".parse().unwrap(),
        "255.255.255.0".parse().unwrap(),
        "192.168.8.50".parse().unwrap(),
        "192.168.8.51".parse().unwrap(),
        3600,
    )
    .unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn assigns_sequential_leases() {
        let config = test_config();
        let mut store = LeaseStore::new(config.clone());
        let first = store.assign("AA:BB:CC:00:00:01", None, None).unwrap();
        let second = store.assign("AA:BB:CC:00:00:02", None, None).unwrap();
        assert_eq!(first.assigned_address.to_string(), "192.168.8.50");
        assert_eq!(second.assigned_address.to_string(), "192.168.8.51");
    }

    #[test]
    fn reuses_existing_lease_for_same_mac() {
        let config = test_config();
        let mut store = LeaseStore::new(config);
        let first = store.assign("AA:BB:CC:00:00:01", None, None).unwrap();
        let second = store.assign("AA:BB:CC:00:00:01", None, None).unwrap();
        assert_eq!(first.assigned_address, second.assigned_address);
    }

    #[test]
    fn returns_pool_exhausted() {
        let config = test_config();
        let mut store = LeaseStore::new(config);
        store.assign("AA:BB:CC:00:00:01", None, None).unwrap();
        store.assign("AA:BB:CC:00:00:02", None, None).unwrap();
        let err = store.assign("AA:BB:CC:00:00:03", None, None).unwrap_err();
        assert_eq!(err, LeaseError::PoolExhausted);
    }

    #[test]
    fn honors_available_requested_address() {
        let config = test_config();
        let mut store = LeaseStore::new(config);
        let lease = store
            .assign_requested(
                "AA:BB:CC:00:00:01",
                "192.168.8.51".parse().unwrap(),
                None,
                None,
            )
            .unwrap();
        assert_eq!(lease.assigned_address.to_string(), "192.168.8.51");
        assert_eq!(lease.state, LeaseState::Acknowledged);
    }
}
