// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/**
 * @title TokenVesting
 * @notice Линейный вестинг токенов команды на 365 дней
 * @dev Управляется владельцем (деплойером), который добавляет бенефициаров.
 *      Бенефициары могут в любой момент вызвать release() для получения заработанных токенов.
 *      Использует паттерн checks-effects-interactions для защиты от reentrancy.
 */
contract TokenVesting is Ownable {
    using SafeERC20 for IERC20;

    // ====================== КОНСТАНТЫ ======================

    /// @notice Продолжительность вестинга — 365 дней в секундах
    uint256 public constant DURATION = 365 days;

    // ====================== НЕИЗМЕНЯЕМЫЕ ПЕРЕМЕННЫЕ ======================

    /// @notice Адрес токена, который распределяется через вестинг
    IERC20 public immutable token;

    /// @notice Временная метка начала вестинга (unix timestamp)
    uint256 public immutable startTime;

    // ====================== СТРУКТУРЫ ======================

    /**
     * @notice Расписание вестинга для одного бенефициара
     * @param allocation Общее количество токенов для вестинга
     * @param released Количество уже выпущенных (claimed) токенов
     */
    struct VestingSchedule {
        uint256 allocation;
        uint256 released;
    }

    // ====================== ХРАНИЛИЩЕ ======================

    /// @notice Маппинг адресов на их расписания вестинга
    mapping(address => VestingSchedule) public schedules;

    /// @notice Общее количество токенов, распределённых по всем расписаниям
    uint256 public totalAllocated;

    // ====================== СОБЫТИЯ ======================

    /**
     * @notice Эмитируется при добавлении нового бенефициара
     * @param beneficiary Адрес бенефициара
     * @param allocation Количество токенов для вестинга
     */
    event BeneficiaryAdded(address indexed beneficiary, uint256 allocation);

    /**
     * @notice Эмитируется при выпуске токенов бенефициару
     * @param beneficiary Адрес получателя
     * @param amount Количество выпущенных токенов
     */
    event TokensReleased(address indexed beneficiary, uint256 amount);

    // ====================== КОНСТРУКТОР ======================

    /**
     * @notice Инициализирует вестинг-контракт
     * @dev startTime должен быть >= block.timestamp, так как вестинг
     *      начинается в момент деплоя или в будущем
     * @param _token Адрес токена GovernanceToken
     * @param _startTime Время начала вестинга (unix timestamp)
     */
    constructor(address _token, uint256 _startTime) Ownable(msg.sender) {
        // Нулевой адрес токена приведёт к невозможности работы контракта
        require(_token != address(0), "TokenVesting: token is zero address");

        // Не позволяем установить время начала в прошлом — вестинг не может ретроактивно начаться
        require(_startTime >= block.timestamp, "TokenVesting: start time in the past");

        token = IERC20(_token);
        startTime = _startTime;
    }

    // ====================== УПРАВЛЕНИЕ БЕНЕФИЦИАРАМИ ======================

    /**
     * @notice Добавляет нового бенефициара с заданным количеством токенов
     * @dev Только владелец (контракт GovernanceToken через setVestingContract → owner) может добавлять.
     *      Контракт должен уже иметь достаточно токенов на балансе.
     * @param beneficiary Адрес бенефициара (члена команды)
     * @param allocation Общее количество токенов для вестинга этого бенефициара
     */
    function addBeneficiary(address beneficiary, uint256 allocation) external onlyOwner {
        // Валидируем адрес — нельзя добавить нулевой адрес
        require(beneficiary != address(0), "TokenVesting: beneficiary is zero address");

        // Нулевое распределение бессмысленно и может указывать на ошибку
        require(allocation > 0, "TokenVesting: allocation must be positive");

        // Предотвращаем дублирование бенефициаров — повторное добавление перезапишет released
        require(
            schedules[beneficiary].allocation == 0,
            "TokenVesting: beneficiary already exists"
        );

        // Контракт должен иметь достаточно токенов для нового распределения
        // Это предотвращает обещание токенов, которых нет
        require(
            totalAllocated + allocation <= token.balanceOf(address(this)),
            "TokenVesting: insufficient token balance for allocation"
        );

        // Сохраняем расписание
        schedules[beneficiary] = VestingSchedule({
            allocation: allocation,
            released:   0
        });

        // Обновляем общую сумму распределённых токенов
        totalAllocated += allocation;

        emit BeneficiaryAdded(beneficiary, allocation);
    }

    // ====================== ВЫПУСК ТОКЕНОВ ======================

    /**
     * @notice Выпускает (claim) все доступные на данный момент токены для вызывающего
     * @dev Использует паттерн Checks-Effects-Interactions (CEI):
     *      1. Checks: проверяем что есть что выпустить
     *      2. Effects: обновляем состояние (released) ДО перевода
     *      3. Interactions: выполняем safeTransfer ПОСЛЕ обновления состояния
     *      Это защищает от reentrancy атак, когда вредоносный контракт мог бы
     *      повторно вызвать release() до обновления released.
     */
    function release() external {
        // CHECKS: вычисляем доступное количество
        uint256 claimable = releasable(msg.sender);
        require(claimable > 0, "TokenVesting: nothing to release");

        // EFFECTS: обновляем состояние ДО перевода (CEI паттерн)
        schedules[msg.sender].released += claimable;

        // INTERACTIONS: выполняем перевод ПОСЛЕ обновления состояния
        // SafeERC20 защищает от токенов, которые возвращают false вместо revert
        token.safeTransfer(msg.sender, claimable);

        emit TokensReleased(msg.sender, claimable);
    }

    // ====================== VIEW ФУНКЦИИ ======================

    /**
     * @notice Вычисляет количество заработанных токенов на текущий момент
     * @dev Линейный вестинг: earned = allocation * elapsed / DURATION
     *      После DURATION возвращает полное allocation.
     * @param beneficiary Адрес бенефициара
     * @return Количество токенов, которые уже заработаны (включая уже выпущенные)
     */
    function vestedAmount(address beneficiary) public view returns (uint256) {
        VestingSchedule memory schedule = schedules[beneficiary];

        // Бенефициар не существует
        if (schedule.allocation == 0) return 0;

        // Вестинг ещё не начался — возвращаем 0
        if (block.timestamp < startTime) return 0;

        uint256 elapsed = block.timestamp - startTime;

        // Вестинг полностью завершён — возвращаем всё allocation
        if (elapsed >= DURATION) return schedule.allocation;

        // Линейный вестинг: пропорционально прошедшему времени
        return schedule.allocation * elapsed / DURATION;
    }

    /**
     * @notice Вычисляет количество токенов доступных для немедленного получения
     * @param beneficiary Адрес бенефициара
     * @return Количество токенов доступных для release()
     */
    function releasable(address beneficiary) public view returns (uint256) {
        // Вычитаем уже выпущенные токены из заработанных
        return vestedAmount(beneficiary) - schedules[beneficiary].released;
    }

    /**
     * @notice Возвращает прогресс вестинга в процентах (0-100)
     * @param beneficiary Адрес бенефициара
     * @return Процент завершения вестинга (0 = не начался, 100 = завершён)
     */
    function vestingProgress(address beneficiary) external view returns (uint256) {
        // Игнорируем beneficiary — прогресс одинаков для всех, зависит только от времени
        // (мы оставляем параметр для совместимости интерфейса и возможной будущей настройки)
        (beneficiary); // silence unused warning
        if (block.timestamp < startTime) return 0;
        uint256 elapsed = block.timestamp - startTime;
        if (elapsed >= DURATION) return 100;
        return elapsed * 100 / DURATION;
    }

    /**
     * @notice Возвращает оставшееся время до полного вестинга в секундах
     * @return Количество секунд до окончания вестинга, 0 если уже закончился
     */
    function timeUntilFullVest() external view returns (uint256) {
        uint256 endTime = startTime + DURATION;
        if (block.timestamp >= endTime) return 0;
        return endTime - block.timestamp;
    }
}
