//
//  ReceiverDiscoveryTests.swift
//  DenonVolumeTests
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import XCTest
@testable import DenonVolume

/// Discovery reads each UPnP device's description with XMLCoder and keeps the Denon and Marantz ones.
final class ReceiverDiscoveryTests: XCTestCase {
    private func description(manufacturer: String, friendlyName: String? = "Living Room") -> Data {
        let friendlyNameElement = friendlyName.map { "<friendlyName>\($0)</friendlyName>" } ?? ""
        return Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0" xmlns:dlna="urn:schemas-dlna-org:device-1-0">
          <specVersion><major>1</major><minor>0</minor></specVersion>
          <device>
            <dlna:X_DLNADOC>DMR-1.50</dlna:X_DLNADOC>
            <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
            \(friendlyNameElement)
            <manufacturer>\(manufacturer)</manufacturer>
            <manufacturerURL>http://www.denon.com</manufacturerURL>
            <modelDescription>AV SURROUND RECEIVER</modelDescription>
            <modelName>*AVR-X3300W</modelName>
            <modelNumber>X3300W</modelNumber>
            <UDN>uuid:5f9ec1b3-ed59-1900-4530-0005cd000000</UDN>
            <iconList>
              <icon><mimetype>image/png</mimetype><width>48</width><height>48</height><depth>24</depth><url>/Icons/48x48.png</url></icon>
            </iconList>
            <serviceList>
              <service>
                <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
                <serviceId>urn:upnp-org:serviceId:RenderingControl</serviceId>
                <SCPDURL>/RenderingControl/desc.xml</SCPDURL>
                <controlURL>/RenderingControl/ctrl</controlURL>
                <eventSubURL>/RenderingControl/evt</eventSubURL>
              </service>
            </serviceList>
            <presentationURL>http://192.168.1.20/</presentationURL>
          </device>
        </root>
        """.utf8)
    }

    func testDecodesADenonDeviceDescription() throws {
        let receiver = try Receiver.fromDeviceDescription(self.description(manufacturer: "Denon"))

        XCTAssertEqual(receiver.device.friendlyName, "Living Room")
        XCTAssertEqual(receiver.device.manufacturer, "Denon")
        XCTAssertEqual(receiver.device.modelDescription, "AV SURROUND RECEIVER")
        XCTAssertEqual(receiver.device.modelName, "*AVR-X3300W")
        XCTAssertEqual(receiver.device.modelNumber, "X3300W")
        XCTAssertNil(receiver.ipAddress)
        XCTAssertTrue(receiver.worksWithCrankIt)
        XCTAssertEqual(receiver.description, "Living Room - X3300W")
    }

    func testOptionalFieldsMayBeMissing() throws {
        let receiver = try Receiver.fromDeviceDescription(self.description(manufacturer: "Denon", friendlyName: nil))

        XCTAssertNil(receiver.device.friendlyName)
        XCTAssertEqual(receiver.description, "Denon - X3300W")
    }

    func testOnlyDenonAndMarantzWorkWithCrankIt() throws {
        XCTAssertTrue(try Receiver.fromDeviceDescription(self.description(manufacturer: "Marantz")).worksWithCrankIt)
        XCTAssertTrue(try Receiver.fromDeviceDescription(self.description(manufacturer: "DENON")).worksWithCrankIt)
        XCTAssertFalse(try Receiver.fromDeviceDescription(self.description(manufacturer: "Sonos, Inc.")).worksWithCrankIt)
    }

    func testTheSameReceiverFoundTwiceIsListedOnce() throws {
        var receivers = [Receiver]()
        var asRenderer = try Receiver.fromDeviceDescription(self.description(manufacturer: "Denon"))
        asRenderer.ipAddress = "192.168.1.20"
        var asHEOSDevice = try Receiver.fromDeviceDescription(self.description(manufacturer: "Denon", friendlyName: "Denon AVR-X3600H"))
        asHEOSDevice.ipAddress = "192.168.1.20"
        var other = asRenderer
        other.ipAddress = "192.168.1.21"

        [asRenderer, asHEOSDevice, other].forEach { receivers.addIfNew($0) }

        XCTAssertEqual(receivers.map { $0.ipAddress }, ["192.168.1.20", "192.168.1.21"])
        XCTAssertEqual(receivers.first?.device.friendlyName, "Living Room", "the first one found stays")
    }

    func testSavedReceiversStillDecode() throws {
        // What the app stores in UserDefaults after discovery; must survive dependency updates.
        let saved = Data(#"[{"ipAddress":"192.168.1.20","device":{"friendlyName":"Living Room","manufacturer":"Denon","modelNumber":"X3300W"}}]"#.utf8)

        let receivers = try JSONDecoder().decode([Receiver].self, from: saved)

        XCTAssertEqual(receivers.count, 1)
        XCTAssertEqual(receivers.first?.ipAddress, "192.168.1.20")
        XCTAssertEqual(receivers.first?.description, "Living Room - X3300W")
    }
}
