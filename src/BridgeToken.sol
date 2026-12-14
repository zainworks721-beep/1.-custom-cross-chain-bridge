// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title BridgeToken
/// @notice Mintable and burnable ERC-20 token deployed on both source and destination chains.
/// @dev SourceBridge burns user tokens via ERC20Burnable.burn(); DestinationBridge mints via authorized minter role.
contract BridgeToken is ERC20, ERC20Burnable, Ownable {
    mapping(address account => bool allowed) private s_minters;

    error BridgeToken__NotMinter();
    error BridgeToken__ZeroAddress();
    error BridgeToken__ZeroAmount();

    event MinterUpdated(address indexed minter, bool allowed);

    modifier onlyMinter() {
        if (!s_minters[msg.sender]) {
            revert BridgeToken__NotMinter();
        }
        _;
    }

    constructor(string memory name_, string memory symbol_, address initialOwner)
        ERC20(name_, symbol_)
        Ownable(initialOwner)
    {}

    /// @notice Grants or revokes minting permission (e.g. for DestinationBridge).
    function setMinter(address minter, bool allowed) external onlyOwner {
        if (minter == address(0)) {
            revert BridgeToken__ZeroAddress();
        }
        s_minters[minter] = allowed;
        emit MinterUpdated(minter, allowed);
    }

    /// @notice Mints `amount` tokens to `to`. Callable only by authorized minters.
    function mint(address to, uint256 amount) external virtual onlyMinter returns (bool) {
        if (to == address(0)) {
            revert BridgeToken__ZeroAddress();
        }
        if (amount == 0) {
            revert BridgeToken__ZeroAmount();
        }
        _mint(to, amount);
        return true;
    }

    function isMinter(address account) external view returns (bool) {
        return s_minters[account];
    }
}
