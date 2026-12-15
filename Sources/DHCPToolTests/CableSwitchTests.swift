import DHCPServerCore
import DHCPToolShared
import Foundation

let cableSwitchTests: [TestCase] = [
    TestCase(name: "CableSwitchTests.lastFreeAddressRechecksUncertainNeighborWithoutRetransmission") {
        for request in [false, true] {
            let rig = CableRig()
            let probe = TransientNeighborProbe(uncertainChecks: 1, resolved: .available)
            let runner = try rig.start(retained: (1...9).map(rig.binding), probe: probe)
            defer { runner.stop() }
            if request {
                rig.packet(.request, device: 0, ip: 50)
            } else {
                rig.packet(.discover, device: 0)
            }
            try await rig.wait { !rig.replies.isEmpty }
            try expectEqual(try rig.replies.map(replyMessageType), [request ? .ack : .offer])
            try expectEqual(try replyYourAddress(rig.replies[0]), rig.binding(0).assignedAddress)
            try expectEqual(probe.count, 2)
        }
    },
    TestCase(name: "CableSwitchTests.uncertainFirstRequestDoesNotGrantAddressWhenConflictConfirmed") {
        let rig = CableRig()
        let probe = TransientNeighborProbe(uncertainChecks: 1, resolved: .occupied)
        let runner = try rig.start(probe: probe)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try rig.replies.map(replyMessageType), [.nak])
        try expectEqual(probe.count, 2)
        try expectEqual(rig.leases, [])
    },
    TestCase(name: "CableSwitchTests.initialRetryCannotQuarantineInFlightAddressForOtherClient") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let probe = InitialTimeoutProbe(gate: gate)
        let runner = try rig.start(probe: probe)
        defer { gate.resume(); runner.stop() }
        rig.packet(.discover, device: 0)
        try await rig.wait { gate.isWaiting }
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        gate.resume()
        try await rig.wait { rig.replies.count >= 2 }
        try expectEqual(try rig.replies.map(replyYourAddress), [rig.binding(0).assignedAddress, rig.binding(1).assignedAddress])
    },
    TestCase(name: "CableSwitchTests.transientProbeAndSendErrorsShareOneRetryLimit") {
        let rig = CableRig()
        rig.failSends(10)
        let probe = InitialTimeoutProbe()
        let runner = try rig.start(probe: probe)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.sends == 3 }
        try await Task.sleep(nanoseconds: 240_000_000)
        try expectEqual(rig.sends, 3)
        try expectEqual(probe.addresses.count, 4)
        try expectEqual(rig.leases, [])
        try expectEqual(rig.replies, [])
        rig.failSends(0)
        rig.packet(.request, device: 1, ip: 50)
        try await rig.wait { !rig.leases.isEmpty }
        try expectEqual(rig.replies.map { $0[33] }, [1])
    },
    TestCase(name: "CableSwitchTests.transientLinkProbeFailureKeepsFirstDiscover") {
        for error in [DHCPAddressConflictProbeError.probeSendFailed(ENETDOWN), .neighborTableCommandFailed(1)] {
            let rig = CableRig()
            let probe = InitialTimeoutProbe(firstError: error)
            let runner = try rig.start(releaseOnDisconnect: true, probe: probe)
            defer { runner.stop() }
            rig.packet(.discover, device: 0)
            try await rig.wait { !rig.replies.isEmpty }
            try expectEqual(try rig.replies.map(replyMessageType), [.offer])
            try expectEqual(probe.addresses, [50, 50])
        }
    },
    TestCase(name: "CableSwitchTests.transientReplyFailureRechecksBeforeCommittingLease") {
        let rig = CableRig()
        rig.failSends(2)
        let runner = try rig.start(releaseOnDisconnect: true)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.sends > 0 }
        try expectEqual(rig.leases.count, 0)
        try await rig.wait { !rig.leases.isEmpty }
        try expectEqual(rig.sends, 3)
        try expectEqual(rig.checkCount, 3)
        try expectEqual(try rig.replies.map(replyMessageType), [.ack])
        try expectEqual(rig.leases.map(\.assignedAddress), [rig.binding(0).assignedAddress])
    },
    TestCase(name: "CableSwitchTests.transientReplyFailureDoesNotCrossCableSwitch") {
        let rig = CableRig()
        rig.failSends(1)
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.sends > 0 }
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.link(true)
        rig.packet(.request, device: 1, ip: 50)
        try await rig.wait { !rig.leases.isEmpty }
        try await Task.sleep(nanoseconds: 200_000_000)
        try expectEqual(rig.replies.map { $0[33] }, [1])
        try expectEqual(rig.leases.count, 1)
    },
    TestCase(name: "CableSwitchTests.initialTimeoutRechecksNextAddressAfterAnotherOffer") {
        let rig = CableRig()
        let probe = InitialTimeoutProbe()
        let runner = try rig.start(probe: probe)
        defer { runner.stop() }
        rig.packet(.discover, device: 0)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count >= 2 }
        try expectEqual(rig.replies.map { $0[33] }, [1, 0])
        try expectEqual(try rig.replies.map(replyYourAddress), [rig.binding(0).assignedAddress, rig.binding(1).assignedAddress])
        try expectEqual(probe.addresses, [50, 50, 51])
    },
    TestCase(name: "CableSwitchTests.initialTimeoutIgnoresMalformedSupersedingPacket") {
        let rig = CableRig()
        let probe = InitialTimeoutProbe()
        let runner = try rig.start(probe: probe)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        rig.packet(.request, device: 0, xid: 42)
        try await rig.wait { !rig.leases.isEmpty }
        try expectEqual(rig.replies.count, 1)
        try expectEqual(try replyMessageType(rig.replies[0]), .ack)
        try expectEqual(probe.addresses, [50, 50])
    },
    TestCase(name: "CableSwitchTests.initialTimeoutStopsOnUnplugOrRelease") {
        for unplug in [true, false] {
            let rig = CableRig()
            let gate = DelayedProbe()
            let probe = InitialTimeoutProbe(gate: gate)
            let runner = try rig.start(probe: probe)
            defer { gate.resume(); runner.stop() }
            rig.packet(.request, device: 0, ip: 50)
            try await rig.wait { gate.isWaiting }
            if unplug {
                rig.link(false)
                try await rig.wait { rig.disconnects == 1 }
                rig.link(true)
            } else {
                rig.packet(.release, device: 0, ip: 50, renewing: true)
            }
            rig.packet(.discover, device: 1)
            try await rig.wait { !rig.replies.isEmpty }
            gate.resume()
            rig.packet(.request, device: 1, ip: 50)
            try await rig.wait { !rig.leases.isEmpty }
            try expectEqual(try replyYourAddress(rig.replies[0]), rig.binding(0).assignedAddress)
            try expectEqual(rig.replies.map { $0[33] }, [1, 1])
        }
    },
    TestCase(name: "CableSwitchTests.initialTimeoutDoesNotApproveOccupiedAddress") {
        for message in [DHCPMessageType.request, .discover] {
            let rig = CableRig()
            let probe = InitialTimeoutProbe(conflict: true)
            let runner = try rig.start(probe: probe)
            defer { runner.stop() }
            rig.packet(message, device: 0, ip: message == .request ? 50 : nil)
            try await rig.wait { !rig.replies.isEmpty }
            try expectEqual(try replyMessageType(rig.replies[0]), message == .request ? .nak : .offer)
            if message == .discover {
                try expectEqual(try replyYourAddress(rig.replies[0]), rig.binding(1).assignedAddress)
                try expectEqual(probe.addresses, [50, 50, 51])
            }
            try expect(rig.leases.isEmpty, "No ACK for a conflict")
        }
    },
    TestCase(name: "CableSwitchTests.hungFirstProbeDoesNotApproveOrBlockTheNextDevice") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let runner = try rig.start(probe: gate)
        defer { gate.resume(); runner.stop() }
        rig.packet(.discover, device: 0)
        try await rig.wait { gate.isWaiting }
        rig.packet(.discover, device: 1)
        for _ in 0..<400 where rig.replies.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        try expectEqual(rig.replies.first?[33], 1)
        try expectEqual(try replyYourAddress(rig.replies[0]), rig.binding(0).assignedAddress)
        try expect(rig.events.contains {
            if case .logEvent(let text) = $0 { return text.contains("ARP 探测超时") }
            return false
        }, "Timeout should be diagnosed, never treated as an available address")
        gate.resume()
        rig.packet(.request, device: 1, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        try await rig.wait { rig.replies.count >= 3 }
        try expectEqual(try rig.replies.filter { $0[33] == 1 }.map(replyMessageType), [.offer, .ack])
        let retried = rig.replies.filter { $0[33] == 0 }
        try expectEqual(try retried.map(replyMessageType), [.offer])
        try expectEqual(try replyYourAddress(retried[0]), rig.binding(1).assignedAddress)
    },
    TestCase(name: "CableSwitchTests.newTransactionDetachesStaleCheckOnSameAddress") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let probe = TransientNeighborProbe(uncertainChecks: 1, delay: gate)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { gate.resume(); runner.stop() }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { gate.isWaiting }
        rig.packet(.request, device: 0, ip: 50, renewing: true, xid: 42)
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(Array(rig.replies[0][4...7]), [0, 0, 0, 42])
        try expect(gate.isWaiting, "The new transaction should not depend on the old probe")
        gate.resume()
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expectEqual(rig.replies.map { $0[33] }, [0, 1])
    },
    TestCase(name: "CableSwitchTests.explicitAckAfterMixedAckRestoresStrictControls") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        let old = try await mixedIdentifierACK(rig)
        try expectEqual(old.acknowledgedByMAC, true)
        rig.advance(5)
        rig.packet(.request, device: 0, ip: 50, renewing: true, sendID: true)
        try await rig.wait { rig.leases.count == 2 }
        let updated = rig.leases[1]
        try expect(updated.acknowledgedByMAC != true, "An ID-bearing ACK revokes the MAC-only exception")
        rig.packet(.release, device: 0, ip: 50, renewing: true)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 4 }
        try expectEqual(try replyYourAddress(rig.replies[3]), rig.binding(1).assignedAddress)
        try expect(!rig.events.contains(.leaseReleased(updated)), "No ID must not release an ID-only binding")
    },
    TestCase(name: "CableSwitchTests.replugAfterStartExtendsSilentLease") { try await verifyRetainedCarrier(disconnectedAtStart: true) },
    TestCase(name: "CableSwitchTests.replugBeforeStartExtendsSilentLease") { try await verifyRetainedCarrier(disconnectedAtStart: false) },
    TestCase(name: "CableSwitchTests.releasedAddressIsCheckedStableMAC") { try await verifyReleasedAddressRechecked(mixed: false) },
    TestCase(name: "CableSwitchTests.releaseMustClearOfferForOriginalIdentifier") { try await verifyReleasedAddressRechecked(mixed: true) },
    TestCase(name: "CableSwitchTests.mixedIdentifierAcceptsDeclineAndReleaseInSession") {
        try await verifyMixedIdentifierControl(.decline, restart: false)
        try await verifyMixedIdentifierControl(.release, restart: false)
    },
    TestCase(name: "CableSwitchTests.retainedRestartAcceptsDecline") { try await verifyMixedIdentifierControl(.decline, restart: true) },
    TestCase(name: "CableSwitchTests.retainedRestartAcceptsRelease") { try await verifyMixedIdentifierControl(.release, restart: true) },
    TestCase(name: "CableSwitchTests.discoverAloneCannotChangeLastACKIdentity") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(rig.leases[0].clientIdentifier, nil)
        rig.advance(1)
        rig.packet(.discover, device: 0, sendID: true)
        try await rig.wait { rig.replies.count == 2 }
        rig.packet(.release, device: 0, ip: 50, renewing: true)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 3 }
        try expectEqual(try replyYourAddress(rig.replies[2]), rig.binding(0).assignedAddress)
    },
    TestCase(name: "CableSwitchTests.validSameTransactionRepeatGetsItsOwnVerificationWindow") {
        try await verifyLateRepeat(xid: 1)
    },
    TestCase(name: "CableSwitchTests.validNewTransactionDuringVerificationGetsOneReply") {
        try await verifyLateRepeat(xid: 42)
    },
    TestCase(name: "CableSwitchTests.expiryWithMatchingOption61") {
        try await verifyNearExpiryRenewal(repeatAfterExpiry: true, repeatID: true)
    },
    TestCase(name: "CableSwitchTests.expiryWithOmittedOption61") {
        try await verifyNearExpiryRenewal(repeatAfterExpiry: true, repeatID: false)
    },
    TestCase(name: "CableSwitchTests.expiryWithoutRepeat") { try await verifyNearExpiryRenewal(repeatAfterExpiry: false) },
    TestCase(name: "CableSwitchTests.expiryWithIdenticalRepeat") { try await verifyNearExpiryRenewal(repeatAfterExpiry: true) },
    TestCase(name: "CableSwitchTests.cancelledVerificationCannotRenewExpiredLeaseByOffer") {
        let rig = CableRig()
        let old = DHCPLease(clientMacAddress: rig.binding(0).clientMacAddress, assignedAddress: rig.binding(9).assignedAddress,
                            assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged)
        let probe = TransientNeighborProbe(uncertainChecks: 1, resolved: .available)
        let runner = try rig.start(retained: [old], probe: probe)
        defer { runner.stop() }
        try await rig.wait { rig.readCount == 1 }
        rig.advance(299.8)
        rig.packet(.request, device: 0, ip: 59, renewing: true)
        rig.packet(.request, device: 0, ip: 51, xid: 2)
        try await rig.wait { rig.replies.count >= 1 }
        try expectEqual(try replyMessageType(rig.replies[0]), .nak)
        try expectEqual(probe.count, 1)
        rig.advance(0.3)
        rig.packet(.discover, device: 0)
        try await rig.wait { rig.replies.count >= 2 }
        // A subsequent packet serializes after any assignment event for the DISCOVER.
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count >= 3 }
        let ip = try replyYourAddress(rig.replies[1])
        try expectEqual(rig.leases.count, 0)
        try expectEqual(ip, rig.binding(0).assignedAddress)
    },
    TestCase(name: "CableSwitchTests.supersededCheckDoesNotBlockExpiredSlot") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let probe = TransientNeighborProbe(uncertainChecks: 1, delay: gate)
        let old = rig.binding(0)
        let runner = try rig.start(retained: [old], probe: probe)
        defer { gate.resume(); runner.stop() }
        try await rig.wait { rig.readCount == 1 }
        rig.advance(299.8)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { gate.isWaiting }
        rig.packet(.request, device: 0, ip: 51, xid: 2)
        try await rig.wait { rig.replies.count == 1 }
        try expectEqual(try replyMessageType(rig.replies[0]), .nak)
        rig.advance(16)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        try expectEqual(try replyYourAddress(rig.replies[1]), old.assignedAddress)
    },
    TestCase(name: "CableSwitchTests.carrierLossCancelsSharedProbe") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let probe = TransientNeighborProbe(uncertainChecks: 1, delay: gate)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { gate.resume(); runner.stop() }
        try await rig.wait { rig.readCount == 1 }
        rig.advance(240)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { gate.isWaiting }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { rig.readCount >= 3 }
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.link(true)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expect(gate.isWaiting, "Old probe must still be suspended during this control")
        try expectEqual(rig.replies.map { $0[33] }, [1])
        try expectEqual(try replyYourAddress(rig.replies[0]), rig.binding(1).assignedAddress)
    },
    TestCase(name: "CableSwitchTests.supersededRetryCannotBlockOtherClients") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let probe = TransientNeighborProbe(uncertainChecks: 1, delay: gate)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { gate.resume(); runner.stop() }
        try await rig.wait { rig.readCount == 1 }
        rig.advance(240)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { gate.isWaiting }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { rig.readCount >= 3 }
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expect(gate.isWaiting, "The duplicate must not block other clients or start a new probe")
        try expectEqual(rig.replies.map { $0[33] }, [1])
        try expectEqual(probe.count, 2)
    },
    TestCase(name: "CableSwitchTests.pendingRequestUsesFreeOrMatchingCachedAddressWithoutRetransmission") {
        for status in [DHCPAddressStatus.available, .cachedClient] {
            let rig = CableRig()
            let probe = TransientNeighborProbe(uncertainChecks: 3, resolved: status)
            let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
            defer { runner.stop() }
            try await rig.queueUnconfirmedRenewal(probe)
            try await rig.wait { !rig.leases.isEmpty }
            try expectEqual(rig.replies.count, 1)
            try expectEqual(try replyMessageType(rig.replies[0]), .ack)
            try expectEqual(rig.leases.first?.expiresAt, rig.now.addingTimeInterval(300))
        }
    },
    TestCase(name: "CableSwitchTests.pendingRenewalHoldsOnlyItsAddressAcrossExpiry") {
        for remaining in [0.2, 1.0] {
            let rig = CableRig()
            let old = DHCPLease(clientMacAddress: rig.binding(0).clientMacAddress, assignedAddress: rig.binding(9).assignedAddress,
                                assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged)
            let probe = TransientNeighborProbe(uncertainChecks: 3)
            let runner = try rig.start(retained: [old], probe: probe)
            defer { runner.stop() }
            try await rig.wait { rig.readCount == 1 }
            rig.advance(300 - remaining)
            rig.link(false)
            try await rig.wait { rig.disconnects == 1 }
            rig.link(true)
            try await rig.wait { probe.count == 1 }
            rig.packet(.request, device: 0, ip: 59, renewing: true)
            try await rig.wait { probe.count >= 3 }
            rig.advance(0.5)
            rig.packet(.request, device: 1, ip: 59)
            rig.packet(.discover, device: 2)
            try await rig.wait { rig.replies.count == 3 && !rig.leases.isEmpty }
            let byMAC = rig.replies.sorted { $0[33] < $1[33] }
            try expectEqual(try byMAC.map { try replyMessageType($0) }, [.ack, .nak, .offer])
            try expectEqual(try replyYourAddress(byMAC[0]), old.assignedAddress)
            try expectEqual(try replyYourAddress(byMAC[2]), rig.binding(0).assignedAddress)
            try expectEqual(rig.leases.map(\.expiresAt), [rig.now.addingTimeInterval(300)])
        }
    },
    TestCase(name: "CableSwitchTests.expiredRetryCannotReplyOrQuarantineWhenProbeFinishes") {
        for status in [DHCPAddressStatus.respondingClient, .occupied] {
            let rig = CableRig()
            let gate = DelayedProbe()
            let probe = TransientNeighborProbe(uncertainChecks: 1, resolved: status, delay: gate)
            let old = rig.binding(0)
            let runner = try rig.start(retained: [old], probe: probe)
            defer { gate.resume(); runner.stop() }
            try await rig.wait { rig.readCount == 1 }
            rig.advance(299.9)
            rig.packet(.request, device: 0, ip: 50, renewing: true)
            try await rig.wait { gate.isWaiting }
            rig.advance(15)
            rig.packet(.discover, device: 1)
            try await rig.wait { rig.replies.contains { $0[33] == 1 } }
            try expectEqual(try replyYourAddress(rig.replies[0]), old.assignedAddress)
            gate.resume()
            rig.packet(.discover, device: 2)
            try await rig.wait { rig.replies.contains { $0[33] == 2 } }
            try expectEqual(rig.replies.map { $0[33] }, [1, 2])
            try expect(!rig.events.contains(.leaseReleased(old)), "An expired retry must not quarantine the previous address")
            try expectEqual(rig.leases, [])
        }
    },
    TestCase(name: "CableSwitchTests.releaseWhileRetryIsInFlightCancelsItWithoutBlockingTheQueue") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let old = rig.binding(0)
        let probe = TransientNeighborProbe(uncertainChecks: 1, delay: gate)
        let runner = try rig.start(retained: [old], probe: probe)
        defer { gate.resume(); runner.stop() }
        try await rig.wait { rig.readCount == 1 }
        rig.advance(299.9)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { gate.isWaiting }
        rig.advance(0.2)
        rig.packet(.release, device: 0, ip: 50, renewing: true)
        try await rig.wait { rig.events.contains(.leaseReleased(old)) }
        rig.packet(.discover, device: 1)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try replyYourAddress(rig.replies[0]), old.assignedAddress)
        gate.resume()
        rig.packet(.request, device: 1, ip: 50)
        try await rig.wait { !rig.leases.isEmpty }
        try expectEqual(rig.replies.map { $0[33] }, [1, 1])
    },
    TestCase(name: "CableSwitchTests.macOnlyAckAllowsMatchingDeclineAndRelease") {
        for command in [DHCPMessageType.decline, .release] {
            let rig = CableRig()
            let runner = try rig.start()
            defer { runner.stop() }
            rig.packet(.discover, device: 0, sendID: true)
            try await rig.wait { rig.replies.count == 1 }
            rig.packet(.request, device: 0, ip: 50, sendID: command == .release)
            try await rig.wait { rig.leases.count == 1 }
            if command == .release {
                rig.advance(120)
                rig.packet(.request, device: 0, ip: 50, renewing: true)
                try await rig.wait { rig.leases.count == 2 }
            }
            guard let binding = rig.leases.last else { throw TestFailure.failed("Expected confirmed lease") }
            try expect(binding.clientIdentifier != nil, "Keep the original identifier")
            rig.packet(command, device: 0, ip: 51, renewing: command == .release)
            // A different address must not invalidate even a matching MAC.
            let marker = rig.replies.count
            rig.packet(.request, device: 2, ip: 50)
            try await rig.wait { rig.replies.count > marker }
            try expectEqual(try replyMessageType(rig.replies[marker]), .nak)
            try expect(!rig.events.contains(.leaseReleased(binding)), "Wrong address removed the lease")
            rig.packet(command, device: 0, ip: 50, renewing: command == .release)
            try await rig.wait { rig.events.contains(.leaseReleased(binding)) }
            let target: UInt8 = command == .decline ? 0 : 1
            let before = rig.replies.count
            rig.packet(.discover, device: target)
            try await rig.wait { rig.replies.count > before }
            try expectEqual(try replyYourAddress(rig.replies[before]), rig.binding(command == .decline ? 1 : 0).assignedAddress)
        }
    },
    TestCase(name: "CableSwitchTests.explicitIdentifierAckRequiresIdentifierForControlMessages") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50, sendID: true)
        try await rig.wait { rig.leases.count == 1 }
        rig.packet(.release, device: 0, ip: 50, renewing: true)
        rig.packet(.decline, device: 0, ip: 50)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        try expect(!rig.events.contains(.leaseReleased(rig.leases[0])), "A MAC alone cannot release an ID-only lease")
        try expectEqual(try replyYourAddress(rig.replies[1]), rig.binding(1).assignedAddress)
        rig.packet(.decline, device: 0, ip: 50, sendID: true)
        try await rig.wait { rig.events.contains(.leaseReleased(rig.leases[0])) }
    },
    TestCase(name: "CableSwitchTests.newRequestSupersedesInFlightVerification") {
        let rig = CableRig()
        let gate = DelayedProbe()
        let probe = TransientNeighborProbe(uncertainChecks: 1, delay: gate)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { gate.resume(); runner.stop() }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { gate.isWaiting }
        rig.packet(.request, device: 0, ip: 51)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try replyMessageType(rig.replies[0]), .nak)
        gate.resume()
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expectEqual(rig.replies.map { $0[33] }, [0, 1])
        try expectEqual(rig.leases, [])
    },
    TestCase(name: "CableSwitchTests.confirmedConflictOnRetryIsQuarantined") {
        let rig = CableRig()
        let old = rig.binding(0)
        let probe = TransientNeighborProbe(uncertainChecks: 1, resolved: .occupied)
        let runner = try rig.start(retained: [old], probe: probe)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try replyMessageType(rig.replies[0]), .nak)
        try expect(rig.events.contains(.leaseReleased(old)), "Conflict must revoke the original binding")
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        try expectEqual(try replyYourAddress(rig.replies[1]), rig.binding(1).assignedAddress)
        try expectEqual(rig.leases, [])
    },
    TestCase(name: "CableSwitchTests.inconclusiveNeighborIsRetriedWithoutClientRetransmission") {
        let rig = CableRig()
        let probe = TransientNeighborProbe(uncertainChecks: 1)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { runner.stop() }
        rig.advance(240)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(probe.count, 2)
        try expectEqual(rig.replies.count, 1)
        try expectEqual(try replyMessageType(rig.replies[0]), .ack)
        try expectEqual(rig.leases.first?.expiresAt, rig.now.addingTimeInterval(300))
    },
    TestCase(name: "CableSwitchTests.freshBackgroundConfirmationAnswersPendingRequestOnce") {
        let rig = CableRig()
        let probe = TransientNeighborProbe(uncertainChecks: 3)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { runner.stop() }
        try await rig.queueUnconfirmedRenewal(probe)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try replyMessageType(rig.replies[0]), .ack)
        try expectEqual(try replyYourAddress(rig.replies[0]), rig.binding(0).assignedAddress)
        try expectEqual(rig.replies.count, 1)
    },
    TestCase(name: "CableSwitchTests.lateConfirmationCannotReplyToAnObsoleteTransaction") {
        let rig = CableRig()
        let probe = TransientNeighborProbe(uncertainChecks: 3)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { runner.stop() }
        try await rig.queueUnconfirmedRenewal(probe)
        rig.advance(16)
        try await rig.wait { !rig.leases.isEmpty }
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expectEqual(rig.replies.map { $0[33] }, [1])
    },
    TestCase(name: "CableSwitchTests.disconnectDropsUnconfirmedRenewalBeforeNextCarrier") {
        let rig = CableRig()
        let probe = TransientNeighborProbe(uncertainChecks: 3)
        let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
        defer { runner.stop() }
        try await rig.queueUnconfirmedRenewal(probe)
        rig.link(false)
        try await rig.wait { rig.disconnects == 2 }
        rig.link(true)
        try await rig.wait { !rig.leases.isEmpty }
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expectEqual(rig.replies.map { $0[33] }, [1])
    },
    TestCase(name: "CableSwitchTests.releaseInvalidatesPendingReplyAndReconnectProbe") {
        let rig = CableRig()
        let probe = TransientNeighborProbe(uncertainChecks: 3)
        let old = rig.binding(0)
        let runner = try rig.start(retained: [old], probe: probe)
        defer { runner.stop() }
        try await rig.queueUnconfirmedRenewal(probe)
        rig.packet(.release, device: 0, ip: 50, renewing: true)
        try await rig.wait { rig.events.contains(.leaseReleased(old)) }
        rig.link(false)
        try await rig.wait { rig.disconnects == 2 }
        rig.link(true)
        rig.packet(.discover, device: 1)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try replyYourAddress(rig.replies[0]), old.assignedAddress)
        try expectEqual(rig.replies.map { $0[33] }, [1])
        try expect(rig.leases.isEmpty, "Released lease must not be extended")
    },
    TestCase(name: "CableSwitchTests.arrivalBeforeLinkNotificationKeepsOriginalBinding") {
        let rig = CableRig()
        let old = rig.binding(9)
        let runner = try rig.start(retained: [old])
        defer { runner.stop() }
        rig.advance(299.9)
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.packet(.discover, device: 9)
        try await rig.wait { rig.readCount >= 2 }
        try expect(rig.replies.isEmpty, "The first packet must wait for carrier")
        rig.advance(0.25)
        rig.link(true)
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(try replyYourAddress(rig.replies[0]), old.assignedAddress)
        try expectEqual(rig.leases[0].expiresAt, rig.now.addingTimeInterval(300))
    },
    TestCase(name: "CableSwitchTests.kernelArrivalBeforeExpirySurvivesLateRead") {
        let rig = CableRig()
        let old = rig.binding(9)
        let runner = try rig.start(retained: [old])
        defer { runner.stop() }
        try await rig.wait { rig.readCount == 1 }
        rig.advance(301)
        rig.packet(.discover, device: 9, receivedAt: old.expiresAt.addingTimeInterval(-0.01))
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try replyYourAddress(rig.replies[0]), old.assignedAddress)
    },
    TestCase(name: "CableSwitchTests.packetAtDeadlineCannotReviveExpiredOwner") {
        let rig = CableRig()
        let old = rig.binding(9)
        let runner = try rig.start(retained: [old])
        defer { runner.stop() }
        try await rig.wait { rig.readCount == 1 }
        rig.advance(300)
        rig.packet(.discover, device: 9, receivedAt: old.expiresAt)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(try replyYourAddress(rig.replies[0]), rig.binding(0).assignedAddress)
        try expect(rig.leases.isEmpty, "An expired reservation cannot be silently extended")
    },
    TestCase(name: "CableSwitchTests.queuedDiscoverUsesArrivalWhileAnotherProbeIsPending") {
        let rig = CableRig()
        let probe = DelayedProbe()
        let old = rig.binding(9)
        let runner = try rig.start(retained: [old], probe: probe)
        defer { probe.resume(); runner.stop() }
        rig.advance(299.9)
        rig.packet(.discover, device: 2)
        try await rig.wait { probe.isWaiting }
        rig.packet(.discover, device: 9)
        try await rig.wait { rig.readCount >= 3 }
        rig.advance(0.12)
        probe.resume()
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(try replyYourAddress(rig.replies[1]), old.assignedAddress)
        try expectEqual(rig.leases.last?.assignedAddress, old.assignedAddress)
    },
    TestCase(name: "CableSwitchTests.firstSweepIncludesAllTenOwnersAcrossExpiry") {
        for device in [0, 9] {
            let rig = CableRig()
            let leases = (0..<10).map { rig.binding($0) }
            let probe = ReconnectBatchProbe(target: leases[device])
            let runner = try rig.start(retained: leases, probe: probe)
            defer { probe.resume(); runner.stop() }
            rig.advance(299.9)
            rig.link(false)
            try await rig.wait { rig.disconnects == 1 }
            rig.link(true)
            try await rig.wait { probe.count == 4 }
            rig.advance(0.12)
            probe.resume()
            try await rig.wait { probe.count == 10 && !rig.leases.isEmpty }
            try expectEqual(rig.leases.map(\.assignedAddress), [leases[device].assignedAddress])
            try expectEqual(rig.leases[0].expiresAt, rig.now.addingTimeInterval(300))
            rig.link(false)
            try await rig.wait { rig.disconnects == 2 }
            rig.link(true)
            rig.packet(.request, device: 10, ip: UInt8(50 + device))
            try await rig.wait { !rig.replies.isEmpty }
            try expectEqual(try replyMessageType(rig.replies[0]), .nak)
        }
    },
    TestCase(name: "CableSwitchTests.optionalIdentifierOnDiscoverStillAllowsMacOnlyRenewal") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.advance(240)
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.link(true)
        rig.packet(.discover, device: 0, sendID: true)
        try await rig.wait { rig.leases.count == 2 }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        rig.packet(.discover, device: 0)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 5 }
        try expectEqual(try replyMessageType(rig.replies[2]), .ack)
        try expectEqual(try replyYourAddress(rig.replies[3]), rig.binding(0).assignedAddress)
        try expectEqual(try replyYourAddress(rig.replies[4]), rig.binding(1).assignedAddress)
        try expectEqual(rig.leases.last?.clientIdentifier, rig.leases[1].clientIdentifier)
    },
    TestCase(name: "CableSwitchTests.silentOwnerProbeStartedBeforeExpiryCanFinishAfterExpiry") {
        let rig = CableRig()
        let old = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:00", assignedAddress: try IPv4Address("192.168.8.50"),
            assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged)
        let snapshots = ARPSnapshotSequence(["", "? (192.168.8.50) at 3c:ec:ef:12:34:0 on en5 ifscope [ethernet]"])
        let probe = ARPAddressConflictProbe(
            neighborTableReader: { _ in snapshots.next() }, probeTrigger: { _, _ in },
            sleeper: { _ in rig.advance(0.12) }, neighborEntryRemover: { _, _ in })
        let runner = try rig.start(retained: [old], probe: probe)
        defer { runner.stop() }
        rig.advance(299.9)
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.link(true)
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(rig.leases[0].assignedAddress, old.assignedAddress)
        try expectEqual(rig.leases[0].expiresAt, rig.now.addingTimeInterval(300))
        try expect(rig.replies.isEmpty, "No DHCP transaction was sent by the returning client")
    },
    TestCase(name: "CableSwitchTests.kernelBufferedRequestFromPreviousConnectionIsIgnored") {
        let rig = CableRig()
        let runner = try rig.start(releaseOnDisconnect: true)
        defer { runner.stop() }
        rig.link(true)
        let arrivedBeforeDisconnect = Date().addingTimeInterval(-1)
        rig.link(false)
        try await rig.wait { rig.events.contains(.leasesClearedOnDisconnect) }
        rig.link(true)
        rig.packet(.request, device: 0, ip: 50, receivedAt: arrivedBeforeDisconnect)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expectEqual(rig.replies.count, 1)
        try expectEqual(try replyYourAddress(rig.replies[0]).description, "192.168.8.50")
    },
    TestCase(name: "CableSwitchTests.uncertainOtherNeighborCannotRevokeOrExtendBinding") {
        let rig = CableRig()
        let lease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:00", assignedAddress: try IPv4Address("192.168.8.50"),
            assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged)
        let probe = ARPAddressConflictProbe(
            neighborTableReader: { _ in "? (192.168.8.50) at 3c:ec:ef:12:34:2 on en5 ifscope [ethernet]" },
            probeTrigger: { _, _ in }, sleeper: { _ in },
            neighborEntryRemover: { address, iface in
                throw DHCPAddressConflictProbeError.neighborEntryRemovalFailed(address.description, iface, 1)
            })
        let runner = try rig.start(retained: [lease], probe: probe)
        defer { runner.stop() }
        rig.advance(240)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expectEqual(rig.replies.count, 1)
        try expectEqual(try replyYourAddress(rig.replies[0]).description, "192.168.8.51")
        try expectEqual(rig.leases.count, 0)
        try expect(!rig.events.contains(.leaseReleased(lease)), "Inconclusive ARP cannot evict the ACK owner")
    },
    TestCase(name: "CableSwitchTests.ackGetsFullLeaseEvenWhenTheProbeIsSlow") {
        let rig = CableRig()
        let probe = DelayedProbe()
        let runner = try rig.start(probe: probe)
        defer { probe.resume(); runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { probe.isWaiting }
        rig.advance(1.5)
        probe.resume()
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(rig.leases.first?.assignedAt, rig.now)
        try expectEqual(rig.leases.first?.expiresAt, rig.now.addingTimeInterval(300))
        rig.advance(299)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        try expectEqual(try replyYourAddress(rig.replies[1]).description, "192.168.8.51")
    },
    TestCase(name: "CableSwitchTests.liveOwnerKeepsBindingWhenMatchingNeighborCannotBeRefreshed") {
        let rig = CableRig()
        let rows = ARPSnapshotSequence(["", "", "", "? (192.168.8.50) at 3c:ec:ef:12:34:0 on en5 ifscope [ethernet]"])
        let probe = ARPAddressConflictProbe(
            neighborTableReader: { _ in rows.next() }, probeTrigger: { _, _ in }, sleeper: { _ in },
            neighborEntryRemover: { addr, iface in
                throw DHCPAddressConflictProbeError.neighborEntryRemovalFailed(addr.description, iface, 1)
            })
        let runner = try rig.start(probe: probe)
        defer { runner.stop() }
        rig.link(true)
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.advance(240)
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.link(true)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { rig.replies.count == 2 }
        rig.packet(.discover, device: 0)
        try await rig.wait { rig.replies.count == 3 }
        try expectEqual(try replyMessageType(rig.replies[1]), .ack)
        try expectEqual(rig.leases.last?.expiresAt, rig.now.addingTimeInterval(300))
        try expect(!rig.events.contains { if case .leaseReleased = $0 { return true }; return false }, "Lease revoked")
        try expectEqual(try replyYourAddress(rig.replies[2]).description, "192.168.8.50")
    },
    TestCase(name: "CableSwitchTests.discoverJustBeforeExpiryKeepsTheOfferExclusive") {
        let rig = CableRig()
        let probe = DelayedProbe()
        let old = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:00", assignedAddress: try IPv4Address("192.168.8.50"),
            assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged)
        let runner = try rig.start(retained: [old], probe: probe)
        defer {
            probe.resume()
            runner.stop()
        }
        rig.advance(299.90)
        rig.packet(.discover, device: 0)
        try await rig.wait { probe.isWaiting }
        rig.advance(0.24)
        probe.resume()
        try await rig.wait { rig.replies.count == 1 }
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.replies.count == 3 }
        try expectEqual(try replyYourAddress(rig.replies[0]).description, "192.168.8.50")
        try expectEqual(try replyMessageType(rig.replies[2]), .ack)
        try expectEqual(rig.leases.first?.expiresAt, rig.now.addingTimeInterval(300))
        try expectEqual(try replyYourAddress(rig.replies[1]).description, "192.168.8.51")
    },
    TestCase(name: "CableSwitchTests.firstClientIdentifierOnDiscoverMigratesAndRenewsReservation") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.advance(240)
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.link(true)
        rig.packet(.discover, device: 0, sendID: true)
        try await rig.wait { rig.replies.count == 2 }
        rig.advance(61)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 3 }
        try expectEqual(rig.leases.count, 2)
        try expect(rig.leases.last?.clientIdentifier != nil, "New client identifier must be persisted")
        try expectEqual(rig.leases.last?.expiresAt, rig.now.addingTimeInterval(239))
        try expectEqual(try replyYourAddress(rig.replies[2]).description, "192.168.8.51")
    },
    TestCase(name: "CableSwitchTests.queuedRequestBeforeDisconnectDoesNotDelayOrDisplaceNextDevice") {
        let rig = CableRig()
        let probe = DelayedProbe()
        let runner = try rig.start(releaseOnDisconnect: true, probe: probe)
        defer {
            probe.resume()
            runner.stop()
        }
        rig.link(true)
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { probe.isWaiting }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        rig.link(false)
        try await rig.wait { rig.events.contains(.leasesClearedOnDisconnect) }
        rig.link(true)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.contains { $0[33] == 1 } }
        try expect(probe.isWaiting, "B must receive an offer before the old probe finishes")
        probe.resume()
        rig.packet(.request, device: 1, ip: 50)
        try await rig.wait { rig.leases.contains { $0.clientMacAddress.hasSuffix(":01") } }
        try expectEqual(rig.replies.map { $0[33] }, [1, 1])
        try expectEqual(try replyYourAddress(rig.replies[0]).description, "192.168.8.50")
    },
    TestCase(name: "CableSwitchTests.silentOwnerCanRecoverAfterFourSeconds") {
        let rig = CableRig()
        // Keep the production ARP wait intervals. Only the peer table and I/O are simulated.
        let probe = ARPAddressConflictProbe(
            neighborTableReader: { _ in
                guard rig.present != nil else { return "" }
                return "? (192.168.8.50) at 3c:ec:ef:12:34:0 on en5 ifscope [ethernet]"
            }, probeTrigger: { _, _ in }, neighborEntryRemover: { _, _ in })
        let runner = try rig.start(probe: probe)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.advance(240)
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.link(true)
        try await Task.sleep(nanoseconds: 4_000_000_000)
        rig.advance(4)
        rig.present = rig.leases[0]
        try await rig.wait { rig.leases.count == 2 }
        try expectEqual(rig.leases[1].expiresAt, rig.now.addingTimeInterval(300))
        rig.link(false)
        try await rig.wait { rig.disconnects == 2 }
        rig.present = nil
        rig.advance(57)
        rig.link(true)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        try expectEqual(try replyYourAddress(rig.replies[1]).description, "192.168.8.51")
    },
    TestCase(name: "CableSwitchTests.disconnectInvalidatesPendingReply") {
        let rig = CableRig()
        let delayed = DelayedProbe()
        let runner = try rig.start(releaseOnDisconnect: true, probe: delayed)
        defer { delayed.resume(); runner.stop() }
        rig.packet(.discover, device: 0)
        try await rig.wait { delayed.isWaiting }
        rig.link(false)
        try await rig.wait { rig.events.contains(.leasesClearedOnDisconnect) }
        rig.link(true)
        delayed.resume()
        rig.packet(.discover, device: 1)
        try await rig.wait { !rig.replies.isEmpty }
        try expectEqual(rig.replies[0][33], 1, "Only B's Discover may be answered on the new link")
        try expectEqual(try replyYourAddress(rig.replies[0]).description, "192.168.8.50")
        try expectEqual(rig.opens, 1)
    },
    TestCase(name: "CableSwitchTests.retryWhenBMCRespondsAfterCarrierIsUp") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.advance(240)
        rig.link(false)
        rig.link(true)
        try await rig.wait { rig.checkCount == 2 }
        rig.present = rig.leases.first
        try await rig.wait { rig.leases.count == 2 }
        try expectEqual(rig.leases[1].expiresAt, rig.now.addingTimeInterval(300))
        try expectEqual(rig.replies.count, 1)
    },
    TestCase(name: "CableSwitchTests.expiredAddressIsNotRevivedOnReconnect") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
        rig.advance(301)
        rig.link(true)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        try expectEqual(try replyYourAddress(rig.replies[1]).description, "192.168.8.50")
        try expectEqual(rig.leases.count, 1)
    },
    TestCase(name: "CableSwitchTests.rapidDisconnectClearsBindingsWithoutReopeningSocket") {
        let rig = CableRig()
        let runner = try rig.start(releaseOnDisconnect: true)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.link(false)
        rig.link(true)
        try await rig.wait { rig.events.contains(.leasesClearedOnDisconnect) }
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 2 }
        try expectEqual(try replyYourAddress(rig.replies[1]).description, "192.168.8.50")
        try expectEqual(rig.opens, 1)
        try expectEqual(rig.closes, 0)
    },
    TestCase(name: "CableSwitchTests.tenServersAndOnlyTheReturningMACGetsFiveMoreMinutes") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        for device: UInt8 in 0..<10 {
            rig.packet(.discover, device: device)
            rig.packet(.request, device: device, ip: 50 + device)
            try await rig.wait { rig.leases.count == Int(device) + 1 }
            rig.link(false)
            try await rig.wait { rig.disconnects == Int(device) + 1 }
            if device < 9 { rig.link(true) }
        }
        try expectEqual(rig.leases.map { $0.assignedAddress.description }, (50...59).map { "192.168.8.\($0)" })
        try expectEqual(rig.replies.count, 20)
        rig.advance(240)
        rig.present = rig.leases[0]
        rig.link(true)
        // No DHCP packet from A. Only its matching live ARP response can refresh the reservation.
        try await rig.wait { rig.leases.count == 11 }
        try expectEqual(rig.leases.last?.clientMacAddress, rig.leases.first?.clientMacAddress)
        try expectEqual(rig.leases.last?.expiresAt, rig.now.addingTimeInterval(300))
        try expectEqual(rig.replies.count, 20)
        rig.advance(61)
        rig.packet(.discover, device: 10)
        try await rig.wait { rig.replies.count == 21 }
        try expectEqual(try replyYourAddress(rig.replies[20]).description, "192.168.8.51")
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 12 }
        try expectEqual(rig.leases.last?.expiresAt, rig.now.addingTimeInterval(300))
        try expectEqual(rig.opens, 1)
    },
    TestCase(name: "CableSwitchTests.discoverRefreshesOnlyAnExistingAcknowledgedReservation") {
        let rig = CableRig()
        let runner = try rig.start()
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.leases.count == 1 }
        rig.advance(240)
        rig.packet(.discover, device: 0)
        try await rig.wait { rig.leases.count == 2 }
        try expectEqual(rig.leases[1].state, .acknowledged)
        try expectEqual(rig.leases[1].expiresAt, rig.now.addingTimeInterval(300))
        try expectEqual(try replyMessageType(rig.replies[1]), .offer)
        rig.advance(61)
        rig.packet(.discover, device: 1)
        try await rig.wait { rig.replies.count == 3 }
        try expectEqual(try replyYourAddress(rig.replies[2]).description, "192.168.8.51")
        try expectEqual(rig.leases.count, 2)
    },
    TestCase(name: "CableSwitchTests.failedCacheRemovalUsesNextCandidateInSameDiscover") {
        let rig = CableRig()
        let probe = ARPAddressConflictProbe(
            neighborTableReader: { _ in "? (192.168.8.50) at 0:1:2:3:4:5 on en5 ifscope [ethernet]" },
            probeTrigger: { _, _ in }, sleeper: { _ in },
            neighborEntryRemover: { address, interfaceId in
                throw DHCPAddressConflictProbeError.neighborEntryRemovalFailed(address.description, interfaceId, 1)
            }
        )
        let runner = try rig.start(probe: probe)
        defer { runner.stop() }
        rig.packet(.discover, device: 0)
        try await rig.wait { rig.replies.count == 1 }
        try expectEqual(try replyYourAddress(rig.replies[0]).description, "192.168.8.51")
        rig.packet(.request, device: 0, ip: 51)
        try await rig.wait { rig.leases.count == 1 }
        try expectEqual(try replyMessageType(rig.replies[1]), .ack)
    },
    TestCase(name: "CableSwitchTests.renewalAfterReleaseAcceptsOwnFreshMAC") {
        let snapshots = ARPSnapshotSequence(["", "? (192.168.8.50) at 3c:ec:ef:12:34:0 on en5 ifscope [ethernet]"])
        let probe = ARPAddressConflictProbe(
            neighborTableReader: { _ in snapshots.next() }, probeTrigger: { _, _ in },
            sleeper: { _ in }, neighborEntryRemover: { _, _ in }
        )
        let rig = CableRig()
        let runner = try rig.start(releaseOnDisconnect: true, probe: probe)
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50, renewing: true)
        try await rig.wait { rig.replies.count == 1 }
        try expectEqual(try replyMessageType(rig.replies[0]), .ack)
    },
    TestCase(name: "CableSwitchTests.restoredLeaseWithDifferentMACIsRechecked") {
        let rig = CableRig()
        let old = DHCPLease(clientMacAddress: "3C:EC:EF:12:34:00", assignedAddress: try IPv4Address("192.168.8.50"),
                            assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged)
        rig.present = DHCPLease(clientMacAddress: "3C:EC:EF:12:34:01", assignedAddress: old.assignedAddress,
                                assignedAt: rig.now, expiresAt: old.expiresAt, state: .acknowledged)
        let runner = try rig.start(retained: [old])
        defer { runner.stop() }
        rig.packet(.request, device: 0, ip: 50)
        try await rig.wait { rig.replies.count == 1 }
        try expectEqual(try replyMessageType(rig.replies[0]), .nak)
        try expectEqual(rig.leases.count, 0)
    }
]

/// In-memory link and datagrams exercise the real receive loop without binding a port.
private final class CableRig: DHCPTransport, DHCPAddressConflictProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let links = AsyncStream<Bool>.makeStream()
    private let packets = AsyncStream<(bytes: [UInt8], receivedAt: Date?)>.makeStream()
    private lazy var iterator = packets.stream.makeAsyncIterator()
    private var time = Date(timeIntervalSince1970: 1_000)
    private var peer: DHCPLease?
    private var writes: [[UInt8]] = []
    private var sendErrors = 0
    private var attempts = 0
    var sends: Int { lock.withLock { attempts } }
    func failSends(_ count: Int) { lock.withLock { sendErrors = count } }
    private var notices: [HelperEvent] = []
    private var openCount = 0
    private var closeCount = 0
    private var checks = 0
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }
    var checkCount: Int { lock.withLock { checks } }
    var opens: Int { lock.withLock { openCount } }
    var closes: Int { lock.withLock { closeCount } }
    var replies: [[UInt8]] { lock.withLock { writes } }
    var events: [HelperEvent] { lock.withLock { notices } }
    var leases: [DHCPLease] { events.compactMap { if case .leaseAssigned(let value) = $0 { return value }; return nil } }
    var disconnects: Int { events.filter { if case .logEvent(let text) = $0 { return text.contains("网线已断开") }; return false }.count }
    var now: Date { lock.withLock { time } }
    func binding(_ device: Int) -> DHCPLease {
        let start = now
        return DHCPLease(clientMacAddress: String(format: "3C:EC:EF:12:34:%02X", device),
                         assignedAddress: IPv4Address(rawValue: 0xc0a80832 + UInt32(device)),
                         assignedAt: start, expiresAt: start.addingTimeInterval(300), state: .acknowledged)
    }
    func advance(_ seconds: TimeInterval) { lock.withLock { time.addTimeInterval(seconds) } }
    var present: DHCPLease? {
        get { lock.withLock { peer } }
        set { lock.withLock { peer = newValue } }
    }
    func start(releaseOnDisconnect: Bool = false, retained: [DHCPLease] = [],
               probe: DHCPAddressConflictProbing? = nil) throws -> DHCPServiceRunner {
        let config = DHCPConfig(interfaceId: "en5", serverAddress: try IPv4Address("192.168.8.1"),
                                subnetMask: try IPv4Address("255.255.255.0"), poolStart: try IPv4Address("192.168.8.50"),
                                poolEnd: try IPv4Address("192.168.8.59"), leaseDurationSeconds: 300,
                                releaseOnDisconnect: releaseOnDisconnect)
        let runner = DHCPServiceRunner(config: config, transport: self, retainedLeases: retained,
                                       addressConflictProbe: probe ?? self, linkStates: { _ in self.links.stream },
                                       clock: { self.now })
        try runner.open()
        Task { await runner.serve { event in self.lock.withLock { self.notices.append(event) } } }
        return runner
    }
    func packet(_ type: DHCPMessageType, device: UInt8, ip: UInt8? = nil, renewing: Bool = false,
                sendID: Bool = false, receivedAt: Date = Date(), xid: UInt32? = nil) {
        var options: [UInt8: [UInt8]] = [53: [type.rawValue]]
        if sendID { options[61] = [1, 0x3c, 0xec, 0xef, 0x12, 0x34, device] }
        if let ip, !renewing { options[50] = [192, 168, 8, ip]; options[54] = [192, 168, 8, 1] }
        let zero = IPv4Address(rawValue: 0)
        let request = DHCPPacket(op: 1, transactionId: xid ?? (UInt32(device) + 1),
                                 clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, device],
                                 clientIPAddress: renewing ? IPv4Address(rawValue: 0xc0a80800 + UInt32(ip ?? 0)) : zero,
                                 yourIPAddress: zero, serverIPAddress: zero, options: options)
        packets.continuation.yield((request.encode(), receivedAt))
    }
    func link(_ active: Bool) { links.continuation.yield(active) }
    func queueUnconfirmedRenewal(_ probe: TransientNeighborProbe) async throws {
        advance(240)
        link(false)
        try await wait { self.disconnects == 1 }
        link(true)
        try await wait { probe.count == 1 }
        packet(.request, device: 0, ip: 50, renewing: true)
        try await wait { self.events.contains {
            if case .logEvent(let message) = $0 { return message.contains("等待重新核实") }
            return false
        } }
        try expect(replies.isEmpty, "No ACK while another neighbor is unverified")
    }
    func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw TestFailure.failed("Missing expected cable event. Last events \(events.suffix(4))")
    }
    func open(interfaceId: String) throws { lock.withLock { openCount += 1 } }
    func receive() async throws -> [UInt8]? { await iterator.next()?.bytes }
    func receiveDatagram() async throws -> (bytes: [UInt8], receivedAt: Date?)? {
        // The next receive starts only once the preceding packet has been enqueued.
        lock.withLock { reads += 1 }
        return await iterator.next()
    }
    func send(_ packet: [UInt8], to destination: IPv4Address) throws {
        try lock.withLock {
            attempts += 1
            if sendErrors > 0 {
                sendErrors -= 1
                throw DHCPUdpTransportError.sendFailed("link changing")
            }
            writes.append(packet)
        }
    }
    func close() {
        lock.withLock { closeCount += 1 }
        links.continuation.finish()
        packets.continuation.finish()
    }
    func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool {
        present?.assignedAddress == address
    }
    func status(of address: IPv4Address, on interfaceId: String, clientMAC: String) async throws -> DHCPAddressStatus {
        lock.withLock {
            checks += 1
            guard let peer, peer.assignedAddress == address else { return .available }
            return peer.clientMacAddress == clientMAC ? .respondingClient : .occupied
        }
    }
}

private final class InitialTimeoutProbe: DHCPAddressConflictProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let gate: DelayedProbe?
    private let conflict: Bool
    private var attempts: [UInt8] = []
    var addresses: [UInt8] { lock.withLock { attempts } }
    private let firstError: DHCPAddressConflictProbeError
    init(gate: DelayedProbe? = nil, conflict: Bool = false, firstError: DHCPAddressConflictProbeError = .timedOut) {
        self.firstError = firstError
        self.gate = gate
        self.conflict = conflict
    }
    func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool {
        let count = lock.withLock {
            attempts.append(UInt8(truncatingIfNeeded: address.rawValue))
            return attempts.count
        }
        if count == 1 { throw firstError }
        if count == 2, let gate { _ = try await gate.isAddressInUse(address, on: interfaceId) }
        return conflict && count == 2
    }
}

private final class TransientNeighborProbe: DHCPAddressConflictProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let uncertainChecks: Int
    private let resolved: DHCPAddressStatus
    private let delay: DelayedProbe?
    private var attempts = 0
    var count: Int { lock.withLock { attempts } }
    init(uncertainChecks: Int, resolved: DHCPAddressStatus = .respondingClient, delay: DelayedProbe? = nil) {
        self.uncertainChecks = uncertainChecks
        self.resolved = resolved
        self.delay = delay
    }
    func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool { false }
    func status(of address: IPv4Address, on interfaceId: String, clientMAC: String) async throws -> DHCPAddressStatus {
        // Only the returning port has a stale neighbor. A new peer sees a free address.
        guard clientMAC.hasSuffix(":00") else { return .available }
        let attempt = lock.withLock { attempts += 1; return attempts }
        guard attempt > uncertainChecks else { return .unverifiedNeighbor }
        if let delay { _ = try await delay.isAddressInUse(address, on: interfaceId) }
        return resolved
    }
}

private final class ReconnectBatchProbe: DHCPAddressConflictProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let target: DHCPLease
    private var checked = Set<IPv4Address>()
    private var pending: [CheckedContinuation<Void, Never>] = []
    private var released = false
    var count: Int { lock.withLock { checked.count } }
    init(target: DHCPLease) { self.target = target }
    func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool { false }
    func status(of address: IPv4Address, on interfaceId: String, clientMAC: String) async throws -> DHCPAddressStatus {
        await withCheckedContinuation { continuation in
            lock.withLock {
                checked.insert(address)
                if released { continuation.resume() } else { pending.append(continuation) }
            }
        }
        return address == target.assignedAddress && clientMAC == target.clientMacAddress ? .respondingClient : .available
    }
    func resume() {
        lock.withLock {
            released = true
            for continuation in pending { continuation.resume() }
            pending.removeAll()
        }
    }
}

/// Simulates a system lookup which completes after its task has been cancelled.
private final class DelayedProbe: DHCPAddressConflictProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CheckedContinuation<Bool, Never>?
    private var released = false
    var isWaiting: Bool { lock.withLock { pending != nil } }
    func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if released || pending != nil { continuation.resume(returning: false) }
                else { pending = continuation }
            }
        }
    }
    func resume() {
        lock.withLock {
            released = true
            pending?.resume(returning: false)
            pending = nil
        }
    }
}

private func mixedIdentifierACK(_ rig: CableRig) async throws -> DHCPLease {
    rig.packet(.discover, device: 0, sendID: true)
    try await rig.wait { rig.replies.count == 1 }
    rig.packet(.request, device: 0, ip: 50)
    try await rig.wait { rig.leases.count == 1 }
    let lease = rig.leases[0]
    try expect(lease.clientIdentifier != nil, "A mixed-identifier ACK must keep its original identifier")
    try expectEqual(try replyMessageType(rig.replies[1]), .ack)
    return lease
}

private func verifyMixedIdentifierControl(_ command: DHCPMessageType, restart: Bool) async throws {
    let first = CableRig()
    let original = try first.start()
    defer { original.stop() }
    let owner = try await mixedIdentifierACK(first)
    let rig: CableRig
    var restarted: DHCPServiceRunner?
    if restart {
        original.stop()
        rig = CableRig()
        rig.advance(1)
        restarted = try rig.start(retained: [owner])
    } else {
        rig = first
        rig.advance(1)
    }
    defer { restarted?.stop() }
    let start = rig.replies.count
    rig.packet(command, device: 0, ip: 50, renewing: command == .release)
    rig.packet(.discover, device: command == .decline ? 0 : 1)
    try await rig.wait { rig.replies.count == start + 1 }
    let next = try replyYourAddress(rig.replies[start])
    try expectEqual(next, rig.binding(command == .decline ? 1 : 0).assignedAddress)
    try expect(rig.events.contains(.leaseReleased(owner)), "Matching MAC-only control must remain valid across a retained restart")
}

private func verifyLateRepeat(xid: UInt32) async throws {
    let rig = CableRig()
    let gate = DelayedProbe()
    let probe = TransientNeighborProbe(uncertainChecks: 1, delay: gate)
    let runner = try rig.start(retained: [rig.binding(0)], probe: probe)
    defer { gate.resume(); runner.stop() }
    try await rig.wait { rig.readCount == 1 }
    rig.advance(240)
    rig.packet(.request, device: 0, ip: 50, renewing: true)
    try await rig.wait { gate.isWaiting }
    rig.advance(14.9)
    rig.packet(.request, device: 0, ip: 50, renewing: true, xid: xid)
    // The second client proves that the repeat was read before the original
    // packet's processing window expires. No second repeat is sent.
    rig.packet(.discover, device: 1)
    try await rig.wait { rig.replies.contains { $0[33] == 1 } }
    rig.advance(0.2)
    gate.resume()
    try await rig.wait { rig.replies.contains { $0[33] == 0 } }
    let replies = try rig.replies.filter { $0[33] == 0 }.map(replyMessageType)
    try expectEqual(replies, [.ack])
}

private func verifyNearExpiryRenewal(repeatAfterExpiry: Bool, repeatID: Bool? = nil) async throws {
    let rig = CableRig()
    let probe = TransientNeighborProbe(uncertainChecks: 4, resolved: .available)
    let hasIdentifier = repeatID != nil
    let old = DHCPLease(clientMacAddress: rig.binding(0).clientMacAddress, assignedAddress: rig.binding(9).assignedAddress,
                        assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged,
                        clientIdentifier: hasIdentifier ? "01:3C:EC:EF:12:34:00" : nil)
    let runner = try rig.start(retained: [old], probe: probe)
    defer { runner.stop() }
    try await rig.wait { rig.readCount == 1 }
    rig.advance(299.8)
    rig.link(false)
    try await rig.wait { rig.disconnects == 1 }
    rig.link(true)
    try await rig.wait { probe.count == 1 }
    rig.packet(.request, device: 0, ip: 59, renewing: true, sendID: hasIdentifier)
    try await rig.wait { probe.count == 3 }
    rig.advance(0.3)
    if repeatAfterExpiry { rig.packet(.request, device: 0, ip: 59, renewing: true, sendID: repeatID ?? false) }
    try await rig.wait { !rig.replies.isEmpty }
    let kind = try replyMessageType(rig.replies[0])
    rig.packet(.discover, device: 0, sendID: hasIdentifier)
    try await rig.wait { rig.replies.count >= 2 }
    let address = try replyYourAddress(rig.replies[1])
    try expectEqual(kind, .ack)
    try expectEqual(address, old.assignedAddress)
}

private func verifyReleasedAddressRechecked(mixed: Bool) async throws {
    let rig = CableRig()
    let runner = try rig.start()
    defer { runner.stop() }
    rig.packet(.discover, device: 0, sendID: mixed)
    try await rig.wait { rig.replies.count == 1 }
    rig.packet(.request, device: 0, ip: 50)
    try await rig.wait { rig.leases.count == 1 }
    let old = rig.leases[0]
    try expectEqual(rig.checkCount, 1)
    rig.packet(.release, device: 0, ip: 50, renewing: true)
    try await rig.wait { rig.events.contains(.leaseReleased(old)) }
    rig.advance(1)
    rig.present = DHCPLease(clientMacAddress: rig.binding(1).clientMacAddress, assignedAddress: old.assignedAddress,
                            assignedAt: rig.now, expiresAt: rig.now.addingTimeInterval(300), state: .acknowledged)
    // The old OFFER must no longer authorize any assignment after a matching RELEASE.
    rig.packet(.discover, device: 0, sendID: mixed, xid: 42)
    try await rig.wait { rig.replies.count == 3 }
    let offered = try replyYourAddress(rig.replies[2])
    rig.packet(.request, device: 0, ip: UInt8(truncatingIfNeeded: offered.rawValue), sendID: mixed, xid: 42)
    try await rig.wait { rig.replies.count == 4 }
    let kind = try replyMessageType(rig.replies[3])
    try expectEqual(Array(rig.replies[3][4...7]), [0, 0, 0, 42])
    try expectEqual(rig.checkCount, 3)
    try expectEqual(offered, rig.binding(1).assignedAddress)
    try expectEqual(kind, .ack)
}

private func verifyRetainedCarrier(disconnectedAtStart: Bool) async throws {
    let rig = CableRig()
    let old = rig.binding(0)
    rig.advance(240)
    rig.present = old
    let runner = try rig.start(retained: [old])
    defer { runner.stop() }
    try await rig.wait { rig.readCount == 1 }
    if disconnectedAtStart {
        rig.link(false)
        try await rig.wait { rig.disconnects == 1 }
    }
    rig.link(true)
    // Silent returning BMC already owns its IP and answers the first live check.
    try await rig.wait { !rig.leases.isEmpty }
    try expectEqual(rig.checkCount, 1)
    try expectEqual(rig.leases.map(\.expiresAt), [rig.now.addingTimeInterval(300)])
}
