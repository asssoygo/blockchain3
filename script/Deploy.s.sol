// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../src/GovernanceToken.sol";
import "../src/TokenVesting.sol";
import "../src/MyGovernor.sol";
import "../src/Box.sol";
import "../src/Treasury.sol";
import "@openzeppelin/contracts/governance/TimelockController.sol";

/**
 * @title Deploy
 * @notice Скрипт развёртки всей DAO governance системы
 *
 * @dev ⚠️  DEMO РЕЖИМ:
 *      - TimelockController minDelay = 10 секунд (PRODUCTION: 2 дня)
 *      - MyGovernor votingDelay = 1 блок (PRODUCTION: 7200 блоков ≈ 1 день)
 *      - MyGovernor votingPeriod = 10 блоков (PRODUCTION: 50400 блоков ≈ 1 неделя)
 *
 *      Порядок развёртки ВАЖЕН — каждый шаг зависит от предыдущего:
 *      1. Token     — нужен до Vesting (адрес токена нужен вестингу)
 *      2. Vesting   — нужен до setVestingContract
 *      3. setVestingContract — переводит токены команды в вестинг
 *      4. Timelock  — нужен до Governor (нужен как параметр)
 *      5. Governor  — нужен до настройки ролей Timelock
 *      6-8. Роли    — КРИТИЧНО: сначала grant, потом revoke admin
 *      9-10. Box и Treasury — владелец должен быть Timelock
 *
 * Запуск:
 *   forge script script/Deploy.s.sol \
 *     --rpc-url $SEPOLIA_RPC_URL \
 *     --private-key $PRIVATE_KEY \
 *     --broadcast --verify
 */
contract Deploy is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer    = vm.addr(deployerKey);

        // Адреса для первоначального распределения токенов
        // В продакшене заменить на реальные адреса (multisig, airdrop контракт, DEX)
        address treasuryAddr  = deployer; // заменить на multisig казны
        address airdropAddr   = deployer; // заменить на airdrop-distributor контракт
        address liquidityAddr = deployer; // заменить на DEX pool контракт

        vm.startBroadcast(deployerKey);

        // ============================================================
        // ШАГ 1: GovernanceToken
        // Deployer получает 40% (токены команды) → перейдут в вестинг на шаге 3
        // treasury получает 30% — будет управляться через governance
        // airdrop  получает 20% — для распределения сообществу
        // liquidity получает 10% — для начальной ликвидности на DEX
        // ============================================================
        GovernanceToken token = new GovernanceToken(
            treasuryAddr,
            airdropAddr,
            liquidityAddr
        );
        console.log("GovernanceToken deployed:", address(token));

        // ============================================================
        // ШАГ 2: TokenVesting
        // block.timestamp + 60 — буфер 60 секунд на случай задержки
        // между симуляцией и реальным деплоем в блокчейн
        // ============================================================
        TokenVesting vesting = new TokenVesting(
            address(token),
            block.timestamp + 60
        );

        // ============================================================
        // ШАГ 3: Перевод токенов команды в вестинг
        // После этого deployer больше не контролирует командные токены
        // vestingInitialized = true — защита от повторного вызова
        // ============================================================
        token.setVestingContract(address(vesting));
        console.log("Team tokens transferred to vesting");

        // ============================================================
        // ШАГ 4: TimelockController
        //
        // ⚠️  DEMO: minDelay = 10 секунд
        // PRODUCTION: minDelay = 2 days (172800 секунд)
        //
        // 2 дня дают сообществу время отреагировать на вредное предложение:
        // - Проверить что будет исполнено
        // - Продать токены если несогласны
        // - Организовать противодействие
        //
        // proposers = [] → добавим Governor на шаге 6
        // executors = [] → добавим address(0) на шаге 7
        // admin = deployer → отзовём на шаге 8 (КРИТИЧНО!)
        // ============================================================
        address[] memory emptyArr = new address[](0);
        TimelockController timelock = new TimelockController(
            10,        // minDelay: 10 сек (DEMO, PRODUCTION: 2 days = 172800)
            emptyArr,  // proposers — добавим на шаге 6
            emptyArr,  // executors — добавим на шаге 7
            deployer   // admin — отзовём на шаге 8
        );
        console.log("TimelockController deployed:", address(timelock));

        // ============================================================
        // ШАГ 5: MyGovernor
        // Связываем token (для голосов) и timelock (для исполнения)
        // ============================================================
        MyGovernor governor = new MyGovernor(IVotes(address(token)), timelock);
        console.log("MyGovernor deployed:", address(governor));

        // ============================================================
        // ШАГ 6: Grant PROPOSER_ROLE → Governor
        // ТОЛЬКО Governor может создавать операции в Timelock.
        // Это гарантирует что ВСЕ исполнения прошли через голосование.
        // ============================================================
        bytes32 PROPOSER_ROLE = timelock.PROPOSER_ROLE();
        timelock.grantRole(PROPOSER_ROLE, address(governor));
        console.log("PROPOSER_ROLE granted to Governor");

        // ============================================================
        // ШАГ 7: Grant EXECUTOR_ROLE → address(0) (любой может исполнять)
        // address(0) = open role = ЛЮБОЙ АДРЕС может вызвать execute().
        // Децентрализует исполнение — не нужен специальный executor.
        // ============================================================
        bytes32 EXECUTOR_ROLE = timelock.EXECUTOR_ROLE();
        timelock.grantRole(EXECUTOR_ROLE, address(0));
        console.log("EXECUTOR_ROLE granted to address(0) (open role)");

        // ============================================================
        // ШАГ 8: Revoke DEFAULT_ADMIN_ROLE от deployer
        // САМЫЙ ВАЖНЫЙ ШАГ для безопасности!
        // После этого никто не может менять роли Timelock без governance.
        // Изменение ролей возможно только через успешное голосование
        // с задержкой Timelock (10 сек DEMO / 2 дня PRODUCTION).
        // ============================================================
        bytes32 ADMIN_ROLE = timelock.DEFAULT_ADMIN_ROLE();
        timelock.revokeRole(ADMIN_ROLE, deployer);
        console.log("DEFAULT_ADMIN_ROLE revoked from deployer");

        // ============================================================
        // ШАГ 9: Box — владелец Timelock
        // Box демонстрирует on-chain governance:
        // только успешное голосование + задержка Timelock
        // может изменить значение через store().
        // ============================================================
        Box box = new Box(address(timelock));
        console.log("Box deployed:", address(box));

        // ============================================================
        // ШАГ 10: Treasury — владелец Timelock
        // Все переводы из казны требуют governance предложения.
        // Никто не может unilaterally вывести средства.
        // ============================================================
        Treasury treasury = new Treasury(address(timelock));
        console.log("Treasury deployed:", address(treasury));

        vm.stopBroadcast();

        // Итоговые адреса — вставить в frontend/index.html
        console.log("\n=== DEPLOYED ADDRESSES ===");
        console.log("GovernanceToken:   ", address(token));
        console.log("TokenVesting:      ", address(vesting));
        console.log("TimelockController:", address(timelock));
        console.log("MyGovernor:        ", address(governor));
        console.log("Box:               ", address(box));
        console.log("Treasury:          ", address(treasury));
        console.log("===========================");
    }
}

