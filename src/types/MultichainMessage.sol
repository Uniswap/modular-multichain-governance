// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {MultichainAction} from "src/types/MultichainAction.sol";

/// @dev Message SenderHub sends through a bridge: an action from governance, and the fields
///      SenderHub adds to it.
/// @param receiverHub Receiver Hub the message targets.
/// @param deadline Last timestamp at which the Receiver Hub makes the calls.
/// @param action Chain the message targets, and the calls for the Receiver Hub to make there.
struct MultichainMessage {
    address receiverHub;
    uint256 deadline;
    MultichainAction action;
}
