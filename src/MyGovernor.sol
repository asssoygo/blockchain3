// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/governance/Governor.sol";
import "@openzeppelin/contracts/governance/extensions/GovernorSettings.sol";
import "@openzeppelin/contracts/governance/extensions/GovernorCountingSimple.sol";
import "@openzeppelin/contracts/governance/extensions/GovernorVotes.sol";
import "@openzeppelin/contracts/governance/extensions/GovernorVotesQuorumFraction.sol";
import "@openzeppelin/contracts/governance/extensions/GovernorTimelockControl.sol";

/**
 * @title MyGovernor
 * @notice Контракт управления DAO — обрабатывает весь жизненный цикл предложений
 *
 * @dev ПОЛНЫЙ ЖИЗНЕННЫЙ ЦИКЛ GOVERNANCE:
 *
 *  ┌─────────┐    ┌─────────┐    ┌────────┐    ┌──────────┐    ┌──────────┐
 *  │ PROPOSE │───▶│ PENDING │───▶│ ACTIVE │───▶│ SUCCEEDED│───▶│  QUEUED  │
 *  └─────────┘    └─────────┘    └────────┘    └──────────┘    └──────────┘
 *                 votingDelay    votingPeriod    queue()         timelock
 *                                                               minDelay
 *                                                                   │
 *                                                        ┌──────────▼──────────┐
 *                                                        │       EXECUTED       │
 *                                                        └─────────────────────┘
 *
 *  ⚠️  DEMO ПАРАМЕТРЫ (для демонстрации полного цикла):
 *  - votingDelay:  1 блок      (PRODUCTION: 7200 блоков ≈ 1 день)
 *  - votingPeriod: 10 блоков   (PRODUCTION: 50400 блоков ≈ 1 неделя)
 *  - proposalThreshold: 10,000 GT
 *  - quorumFraction: 4%
 */
contract MyGovernor is
    Governor,
    GovernorSettings,
    GovernorCountingSimple,
    GovernorVotes,
    GovernorVotesQuorumFraction,
    GovernorTimelockControl
{
    /**
     * @notice Инициализирует Governor со всеми параметрами
     * @param _token    Адрес GovernanceToken (должен реализовывать IVotes)
     * @param _timelock Адрес TimelockController для исполнения предложений
     */
    constructor(IVotes _token, TimelockController _timelock)
        Governor("MyGovernor")
        GovernorSettings(
            1,          // votingDelay: 1 блок (DEMO, PRODUCTION: 7200 блоков ≈ 1 день)
            10,         // votingPeriod: 10 блоков (DEMO, PRODUCTION: 50400 блоков ≈ 1 неделя)
            10_000e18   // proposalThreshold: 10,000 GT — барьер против спама
        )
        GovernorVotes(_token)
        GovernorVotesQuorumFraction(4) // 4% от total supply для кворума
        GovernorTimelockControl(_timelock)
    {}

    // =====================================================================
    // ОБЯЗАТЕЛЬНЫЕ OVERRIDE — разрешение конфликтов множественного наследования
    // =====================================================================

    /**
     * @notice Задержка от создания до начала голосования
     * @return Количество блоков задержки
     *         DEMO: 1 блок | PRODUCTION: 7200 блоков ≈ 1 день
     */
    function votingDelay()
        public
        view
        override(Governor, GovernorSettings)
        returns (uint256)
    {
        return super.votingDelay();
    }

    /**
     * @notice Продолжительность периода голосования
     * @return Количество блоков голосования
     *         DEMO: 10 блоков | PRODUCTION: 50400 блоков ≈ 1 неделя
     */
    function votingPeriod()
        public
        view
        override(Governor, GovernorSettings)
        returns (uint256)
    {
        return super.votingPeriod();
    }

    /**
     * @notice Минимальное количество токенов для создания предложения
     * @return Порог токенов: 10,000 GT = 10_000e18 (1% от total supply)
     */
    function proposalThreshold()
        public
        view
        override(Governor, GovernorSettings)
        returns (uint256)
    {
        return super.proposalThreshold();
    }

    /**
     * @notice Минимальное количество голосов для достижения кворума
     * @dev Вычисляет 4% от getPastTotalSupply на блоке снапшота.
     *      Снапшот защищает от манипуляций — нельзя купить токены
     *      после создания предложения и повлиять на кворум.
     * @param blockNumber Номер блока снапшота предложения
     */
    function quorum(uint256 blockNumber)
        public
        view
        override(Governor, GovernorVotesQuorumFraction)
        returns (uint256)
    {
        return super.quorum(blockNumber);
    }

    /**
     * @notice Возвращает текущее состояние предложения
     * @dev GovernorTimelockControl расширяет логику Governor.state():
     *      - Queued: операция в TimelockController
     *      - Executed: операция isOperationDone()
     *      - Canceled: операция отменена
     */
    function state(uint256 proposalId)
        public
        view
        override(Governor, GovernorTimelockControl)
        returns (ProposalState)
    {
        return super.state(proposalId);
    }

    /**
     * @notice Проверяет необходимость постановки в очередь
     * @dev Всегда true — все предложения проходят через TimelockController.
     *      Это обеспечивает задержку перед исполнением для защиты сообщества.
     */
    function proposalNeedsQueuing(uint256 proposalId)
        public
        view
        override(Governor, GovernorTimelockControl)
        returns (bool)
    {
        return super.proposalNeedsQueuing(proposalId);
    }

    /**
     * @notice Создаёт новое предложение для голосования
     * @dev Явная проверка порога токенов + валидация параметров.
     *
     *      ЖИЗНЕННЫЙ ЦИКЛ ПОСЛЕ СОЗДАНИЯ:
     *      1. Pending  → ждём votingDelay блоков
     *      2. Active   → голосование открыто votingPeriod блоков
     *      3a. Defeated → кворум не набран ИЛИ больше Against голосов
     *      3b. Succeeded → кворум достигнут И больше For голосов
     *      4. Queued   → queue() ставит в TimelockController
     *      5. Executed → execute() исполняет после minDelay
     *
     * @param targets     Адреса контрактов для вызова
     * @param values      ETH для отправки каждому контракту
     * @param calldatas   Закодированные вызовы функций
     * @param description Текстовое описание предложения
     * @return proposalId Уникальный идентификатор предложения
     */
    function propose(
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        string memory description
    ) public override returns (uint256) {
        // Проверяем voting power proposer-а на предыдущем блоке (snapshot)
        address proposer = msg.sender;
        uint256 proposerVotes = getVotes(proposer, clock() - 1);
        require(
            proposerVotes >= proposalThreshold(),
            "MyGovernor: proposer votes below proposal threshold"
        );

        // Базовая валидация параметров предложения
        require(targets.length > 0, "MyGovernor: empty proposal");
        require(
            targets.length == values.length &&
            targets.length == calldatas.length,
            "MyGovernor: invalid proposal length"
        );

        return super.propose(targets, values, calldatas, description);
    }

    /**
     * @notice Ставит успешное предложение в очередь TimelockController
     * @dev Вызывает TimelockController.scheduleBatch() с минимальной задержкой.
     *      DEMO: 10 секунд | PRODUCTION: 2 дня
     */
    function _queueOperations(
        uint256 proposalId,
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        bytes32 descriptionHash
    ) internal override(Governor, GovernorTimelockControl) returns (uint48) {
        return super._queueOperations(proposalId, targets, values, calldatas, descriptionHash);
    }

    /**
     * @notice Исполняет предложение через TimelockController
     * @dev TimelockController проверяет:
     *      1. Операция существует в очереди
     *      2. Прошло минимальное время задержки
     *      3. Операция не отменена и не исполнена ранее
     */
    function _executeOperations(
        uint256 proposalId,
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        bytes32 descriptionHash
    ) internal override(Governor, GovernorTimelockControl) {
        super._executeOperations(proposalId, targets, values, calldatas, descriptionHash);
    }

    /**
     * @notice Отменяет предложение (и операцию в Timelock если уже в очереди)
     */
    function _cancel(
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        bytes32 descriptionHash
    ) internal override(Governor, GovernorTimelockControl) returns (uint256) {
        return super._cancel(targets, values, calldatas, descriptionHash);
    }

    /**
     * @notice Возвращает адрес исполнителя — TimelockController
     * @dev Контракты проверяют msg.sender == timelock при исполнении.
     *      Box.store() и Treasury.transfer() доступны только TimelockController.
     */
    function _executor()
        internal
        view
        override(Governor, GovernorTimelockControl)
        returns (address)
    {
        return super._executor();
    }

    /**
     * @notice Проверяет поддержку интерфейсов ERC-165
     */
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(Governor)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }
}
