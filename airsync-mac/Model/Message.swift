//
//  Message.swift
//  airsync-mac
//
//  Created by Sameera Sandakelum on 2025-07-29.
//
import Foundation

enum MessageType: String, Codable {
    case device
    case macInfo
    case notification
    case notificationAction
    case notificationActionResponse
    case notificationUpdate
    case status
    case dismissalResponse
    case mediaControlResponse
    case macMediaControl
    case macMediaControlResponse
    case appIcons
    case clipboardUpdate
    case callEvent = "call_event"
    case callProgress = "call_progress"
    case callControl
    case callControlResponse
    // file transfer
    case fileTransferInit
    case fileChunk
    case fileTransferComplete
    case fileChunkAck
    case transferVerified
    case fileTransferCancel
    // wake up / quick connect
    case wakeUpRequest
    // sent by Android right before it closes the socket for a user-initiated disconnect
    case userDisconnected
    case pong
    // remote control (Mac)
    case remoteControl
    case volumeControl // outgoing from Mac (legacy/other direction)
    case macVolume     // outgoing from Mac
    case toggleAppNotif // outgoing from Mac
    // file browser
    case browseLs
    case browseData
    // from the phone: Do Not Disturb, ringing, Essentials' Island, and the volume after changing it
    case phoneState
    case islandIcon
    case islandItems
    case volumeControlResponse
    // from the phone: its headphones and calls, and where to send sound
    case audioOutput
    case audioReady
    case audioAnswer
    case audioVolume
    case mirrorTouch
    case fileDrag
    // from the phone: what was just taken with it, and its camera
    case newPhotos
    case webcamReady
    case webcamState
}

struct Message: Codable {
    let type: MessageType
    let data: CodableValue
}
