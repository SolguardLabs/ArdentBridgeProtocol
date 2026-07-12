// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Script, console2 } from "forge-std/Script.sol";

import { ArdentBridge } from "../src/ArdentBridge.sol";
import { ProtocolAccessManager, Roles } from "../src/access/ProtocolAccessManager.sol";
import { AssetRegistry } from "../src/core/AssetRegistry.sol";
import { BridgeAccounting } from "../src/core/BridgeAccounting.sol";
import { BridgeReceipt } from "../src/core/BridgeReceipt.sol";
import { DailyRateLimiter } from "../src/core/DailyRateLimiter.sol";
import { FeeController } from "../src/core/FeeController.sol";
import { OperatorRegistry } from "../src/core/OperatorRegistry.sol";
import { ReserveVault } from "../src/core/ReserveVault.sol";
import { SettlementVerifier } from "../src/core/SettlementVerifier.sol";
import { WrappedAssetFactory } from "../src/tokens/WrappedAssetFactory.sol";

contract DeployArdent is Script {
    struct Deployment {
        ProtocolAccessManager authority;
        AssetRegistry assetRegistry;
        DailyRateLimiter rateLimiter;
        FeeController feeController;
        OperatorRegistry operatorRegistry;
        SettlementVerifier settlementVerifier;
        BridgeReceipt receiptToken;
        ReserveVault reserveVault;
        BridgeAccounting accounting;
        WrappedAssetFactory wrappedAssetFactory;
        ArdentBridge bridge;
    }

    function run() external returns (Deployment memory deployment) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address treasury = vm.envOr("ARDENT_TREASURY", deployer);

        vm.startBroadcast(deployerKey);

        deployment.authority = new ProtocolAccessManager(deployer);
        deployment.assetRegistry = new AssetRegistry(address(deployment.authority));
        deployment.rateLimiter = new DailyRateLimiter(address(deployment.authority));
        deployment.feeController = new FeeController(address(deployment.authority), treasury);
        deployment.operatorRegistry = new OperatorRegistry(address(deployment.authority), 1 days);
        deployment.settlementVerifier = new SettlementVerifier(
            address(deployment.authority), address(deployment.operatorRegistry), 6667, 1
        );
        deployment.receiptToken = new BridgeReceipt(
            address(deployment.authority),
            "Ardent Bridge Receipt",
            "ABR",
            "https://receipts.ardentbridge.local/"
        );
        deployment.reserveVault = new ReserveVault(address(deployment.authority));
        deployment.accounting = new BridgeAccounting(address(deployment.authority));
        deployment.wrappedAssetFactory = new WrappedAssetFactory(address(deployment.authority));
        deployment.bridge = new ArdentBridge(
            address(deployment.authority),
            address(deployment.assetRegistry),
            address(deployment.rateLimiter),
            address(deployment.feeController),
            address(deployment.settlementVerifier),
            address(deployment.receiptToken),
            address(deployment.reserveVault),
            address(deployment.accounting)
        );

        deployment.authority.grantRole(Roles.ASSET_ADMIN, deployer);
        deployment.authority.grantRole(Roles.OPERATOR_ADMIN, deployer);
        deployment.authority.grantRole(Roles.GUARDIAN, deployer);
        deployment.authority.grantRole(Roles.TREASURY, deployer);
        deployment.authority.grantRole(Roles.BRIDGE, address(deployment.bridge));

        vm.stopBroadcast();

        console2.log("ArdentBridge", address(deployment.bridge));
        console2.log("AccessManager", address(deployment.authority));
        console2.log("AssetRegistry", address(deployment.assetRegistry));
        console2.log("OperatorRegistry", address(deployment.operatorRegistry));
        console2.log("SettlementVerifier", address(deployment.settlementVerifier));
        console2.log("WrappedAssetFactory", address(deployment.wrappedAssetFactory));
    }
}
