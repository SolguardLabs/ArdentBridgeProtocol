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
import { BridgeGovernanceTimelock } from "../src/governance/BridgeGovernanceTimelock.sol";
import { BridgeCheckpointRegistry } from "../src/monitoring/BridgeCheckpointRegistry.sol";
import { BridgeRiskEngine } from "../src/risk/BridgeRiskEngine.sol";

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
        BridgeGovernanceTimelock timelock;
        BridgeCheckpointRegistry checkpoints;
        BridgeRiskEngine riskEngine;
    }

    struct DeploymentConfig {
        address admin;
        address guardian;
        address keeper;
        address treasury;
        address treasuryAdmin;
        string receiptBaseURI;
        uint48 heartbeatTimeout;
        uint16 quorumBps;
        uint256 minimumQuorumWeight;
        uint64 governanceDelay;
        uint64 governanceGrace;
    }

    function run() external returns (Deployment memory deployment) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        DeploymentConfig memory config = _loadConfig(deployer);

        vm.startBroadcast(deployerKey);

        deployment.authority = new ProtocolAccessManager(deployer);
        deployment.assetRegistry = new AssetRegistry(address(deployment.authority));
        deployment.rateLimiter = new DailyRateLimiter(address(deployment.authority));
        deployment.feeController = new FeeController(address(deployment.authority), config.treasury);
        deployment.operatorRegistry =
            new OperatorRegistry(address(deployment.authority), config.heartbeatTimeout);
        deployment.settlementVerifier = new SettlementVerifier(
            address(deployment.authority),
            address(deployment.operatorRegistry),
            config.quorumBps,
            config.minimumQuorumWeight
        );
        deployment.receiptToken = new BridgeReceipt(
            address(deployment.authority), "Ardent Bridge Receipt", "ABR", config.receiptBaseURI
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
        deployment.timelock = new BridgeGovernanceTimelock(
            address(deployment.authority), config.governanceDelay, config.governanceGrace
        );
        deployment.checkpoints = new BridgeCheckpointRegistry(
            address(deployment.authority),
            address(deployment.bridge),
            address(deployment.assetRegistry),
            address(deployment.rateLimiter),
            address(deployment.accounting),
            address(deployment.reserveVault),
            address(deployment.operatorRegistry),
            address(deployment.settlementVerifier)
        );
        deployment.riskEngine = new BridgeRiskEngine();

        deployment.authority.grantRole(Roles.GOVERNOR, address(deployment.timelock));
        deployment.authority.grantRole(Roles.ASSET_ADMIN, address(deployment.timelock));
        deployment.authority.grantRole(Roles.OPERATOR_ADMIN, address(deployment.timelock));
        deployment.authority.grantRole(Roles.GUARDIAN, config.guardian);
        deployment.authority.grantRole(Roles.TREASURY, config.treasuryAdmin);
        deployment.authority.grantRole(Roles.KEEPER, config.keeper);
        deployment.authority.grantRole(Roles.BRIDGE, address(deployment.bridge));

        if (config.admin != deployer) {
            deployment.authority.grantRole(Roles.DEFAULT_ADMIN_ROLE, config.admin);
            deployment.authority.grantRole(Roles.GOVERNOR, config.admin);
            deployment.authority.renounceRole(Roles.GOVERNOR, deployer);
            deployment.authority.renounceRole(Roles.DEFAULT_ADMIN_ROLE, deployer);
        }

        vm.stopBroadcast();

        console2.log("ArdentBridge", address(deployment.bridge));
        console2.log("AccessManager", address(deployment.authority));
        console2.log("AssetRegistry", address(deployment.assetRegistry));
        console2.log("OperatorRegistry", address(deployment.operatorRegistry));
        console2.log("SettlementVerifier", address(deployment.settlementVerifier));
        console2.log("WrappedAssetFactory", address(deployment.wrappedAssetFactory));
        console2.log("GovernanceTimelock", address(deployment.timelock));
        console2.log("CheckpointRegistry", address(deployment.checkpoints));
        console2.log("RiskEngine", address(deployment.riskEngine));
    }

    function _loadConfig(address deployer) internal view returns (DeploymentConfig memory config) {
        config.admin = vm.envOr("ARDENT_ADMIN", deployer);
        config.guardian = vm.envOr("ARDENT_GUARDIAN", config.admin);
        config.keeper = vm.envOr("ARDENT_KEEPER", config.admin);
        config.treasury = vm.envOr("ARDENT_TREASURY", deployer);
        config.treasuryAdmin = vm.envOr("ARDENT_TREASURY_ADMIN", config.admin);
        config.receiptBaseURI =
            vm.envOr("ARDENT_RECEIPT_BASE_URI", string("https://receipts.ardentbridge.example/"));
        config.heartbeatTimeout = _envUint48("ARDENT_HEARTBEAT_TIMEOUT", 1 days);
        config.quorumBps = _envUint16("ARDENT_QUORUM_BPS", 6667);
        config.minimumQuorumWeight = vm.envOr("ARDENT_MINIMUM_QUORUM_WEIGHT", uint256(1));
        config.governanceDelay = _envUint64("ARDENT_GOVERNANCE_DELAY", 2 days);
        config.governanceGrace = _envUint64("ARDENT_GOVERNANCE_GRACE", 7 days);
    }

    function _envUint64(string memory name, uint256 defaultValue)
        internal
        view
        returns (uint64 value)
    {
        uint256 configured = vm.envOr(name, defaultValue);
        require(configured <= type(uint64).max, "deployment value exceeds uint64");
        value = uint64(configured);
    }

    function _envUint48(string memory name, uint256 defaultValue)
        internal
        view
        returns (uint48 value)
    {
        uint256 configured = vm.envOr(name, defaultValue);
        require(configured <= type(uint48).max, "deployment value exceeds uint48");
        value = uint48(configured);
    }

    function _envUint16(string memory name, uint256 defaultValue)
        internal
        view
        returns (uint16 value)
    {
        uint256 configured = vm.envOr(name, defaultValue);
        require(configured <= type(uint16).max, "deployment value exceeds uint16");
        value = uint16(configured);
    }
}
