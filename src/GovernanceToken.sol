// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Votes.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/Nonces.sol";

/**
 * @title GovernanceToken
 * @notice Токен управления DAO с поддержкой голосования и делегирования
 * @dev Распределяет 1 млн токенов при деплое согласно токеномике:
 *      40% команде (через вестинг), 30% казне, 20% аирдроп, 10% ликвидность
 */
contract GovernanceToken is ERC20, ERC20Permit, ERC20Votes, Ownable {
    // ====================== КОНСТАНТЫ ======================

    /// @notice Общее предложение токенов - 1 миллион с 18 десятичными знаками
    uint256 public constant TOTAL_SUPPLY = 1_000_000e18;

    /// @notice Доля команды (через вестинг для удержания)
    uint256 public constant TEAM_PERCENT = 40;

    /// @notice Доля казны DAO для финансирования предложений
    uint256 public constant TREASURY_PERCENT = 30;

    /// @notice Доля для аирдропа сообществу
    uint256 public constant AIRDROP_PERCENT = 20;

    /// @notice Доля для начальной ликвидности на DEX
    uint256 public constant LIQUIDITY_PERCENT = 10;

    // ====================== СОСТОЯНИЕ ======================

    /// @notice Адрес вестинг-контракта для токенов команды
    address public vestingContract;

    /// @notice Флаг инициализации вестинга - предотвращает повторную установку
    bool public vestingInitialized;

    // ====================== СОБЫТИЯ ======================

    /**
     * @notice Эмитируется при первоначальном распределении токенов
     * @param team Адрес команды (деплойер), получил teamAmount для вестинга
     * @param treasury Адрес казны
     * @param airdrop Адрес для аирдропа
     * @param liquidity Адрес для ликвидности
     */
    event TokensDistributed(
        address indexed team,
        address indexed treasury,
        address indexed airdrop,
        address liquidity,
        uint256 teamAmount,
        uint256 treasuryAmount,
        uint256 airdropAmount,
        uint256 liquidityAmount
    );

    /**
     * @notice Эмитируется при установке вестинг-контракта и переводе токенов команды
     * @param vestingContract Адрес вестинг-контракта
     * @param teamAmount Количество переведённых токенов команды
     */
    event VestingContractSet(address indexed vestingContract, uint256 teamAmount);

    // ====================== КОНСТРУКТОР ======================

    /**
     * @notice Инициализирует токен и распределяет все токены согласно токеномике
     * @dev Токены команды изначально у деплойера, затем переводятся в вестинг
     * @param treasury Адрес казны DAO (получит 30%)
     * @param airdrop Адрес для аирдропа (получит 20%)
     * @param liquidity Адрес пула ликвидности (получит 10%)
     */
    constructor(
        address treasury,
        address airdrop,
        address liquidity
    )
        ERC20("GovToken", "GT")
        ERC20Permit("GovToken")
        Ownable(msg.sender)
    {
        // Валидируем все адреса — нельзя навсегда заблокировать токены на нулевом адресе
        require(treasury != address(0), "GovernanceToken: treasury is zero address");
        require(airdrop != address(0), "GovernanceToken: airdrop is zero address");
        require(liquidity != address(0), "GovernanceToken: liquidity is zero address");

        // Вычисляем доли на основе процентов
        uint256 teamAmount      = TOTAL_SUPPLY * TEAM_PERCENT      / 100;
        uint256 treasuryAmount  = TOTAL_SUPPLY * TREASURY_PERCENT  / 100;
        uint256 airdropAmount   = TOTAL_SUPPLY * AIRDROP_PERCENT   / 100;
        uint256 liquidityAmount = TOTAL_SUPPLY * LIQUIDITY_PERCENT / 100;

        // Проверяем что сумма долей = TOTAL_SUPPLY (защита от ошибок округления при изменении процентов)
        require(
            teamAmount + treasuryAmount + airdropAmount + liquidityAmount == TOTAL_SUPPLY,
            "GovernanceToken: distribution does not sum to total supply"
        );

        // Токены команды минтим деплойеру — он затем переведёт их в вестинг через setVestingContract
        _mint(msg.sender, teamAmount);

        // Казна получает токены сразу — управляется через governance
        _mint(treasury, treasuryAmount);

        // Адрес аирдропа получает токены для раздачи сообществу
        _mint(airdrop, airdropAmount);

        // Ликвидность минтим сразу для создания пула на DEX
        _mint(liquidity, liquidityAmount);

        emit TokensDistributed(
            msg.sender,
            treasury,
            airdrop,
            liquidity,
            teamAmount,
            treasuryAmount,
            airdropAmount,
            liquidityAmount
        );
    }

    // ====================== УПРАВЛЕНИЕ ВЕСТИНГОМ ======================

    /**
     * @notice Устанавливает адрес вестинг-контракта и переводит токены команды
     * @dev Может быть вызвана только один раз, только владельцем.
     *      После вызова vestingInitialized = true предотвращает повторные вызовы.
     * @param _vesting Адрес задеплоенного контракта TokenVesting
     */
    function setVestingContract(address _vesting) external onlyOwner {
        // Не разрешаем устанавливать нулевой адрес — иначе токены сгорят
        require(_vesting != address(0), "GovernanceToken: vesting is zero address");

        // Однократная инициализация — предотвращает атаку смены адреса вестинга
        require(!vestingInitialized, "GovernanceToken: vesting already initialized");

        uint256 teamAmount = TOTAL_SUPPLY * TEAM_PERCENT / 100;

        // Проверяем что деплойер ещё не потратил токены команды
        require(
            balanceOf(msg.sender) >= teamAmount,
            "GovernanceToken: insufficient team token balance"
        );

        vestingContract = _vesting;
        vestingInitialized = true;

        // Переводим все токены команды в вестинг — с этого момента владелец не может ими управлять
        _transfer(msg.sender, _vesting, teamAmount);

        emit VestingContractSet(_vesting, teamAmount);
    }

    // ====================== VIEW ФУНКЦИИ ======================

    /**
     * @notice Возвращает текущую голосующую силу адреса
     * @dev Голосующая сила = делегированные токены. Без делегирования = 0.
     * @param account Адрес для проверки
     * @return Количество голосов в текущем блоке
     */
    function getVotingPower(address account) external view returns (uint256) {
        return getVotes(account);
    }

    /**
     * @notice Возвращает голосующую силу адреса в определённом блоке (снапшот)
     * @dev Используется Governor для подсчёта голосов — защищает от flash loan атак
     * @param account Адрес для проверки
     * @param blockNumber Номер блока снапшота
     * @return Количество голосов в указанном блоке
     */
    function getVotingPowerAt(address account, uint256 blockNumber) external view returns (uint256) {
        return getPastVotes(account, blockNumber);
    }

    // ====================== ОБЯЗАТЕЛЬНЫЕ OVERRIDE ======================

    /**
     * @notice Переопределяет _update для синхронизации снапшотов голосующей силы
     * @dev ERC20 и ERC20Votes оба определяют _update.
     *      ERC20Votes._update вызывает super._update (ERC20) и затем обновляет checkpoints.
     *      Явный override разрешает конфликт линеаризации C3.
     */
    function _update(address from, address to, uint256 value)
        internal
        override(ERC20, ERC20Votes)
    {
        // super следует MRO: ERC20Votes._update → ERC20._update
        super._update(from, to, value);
    }

    /**
     * @notice Переопределяет nonces для разрешения конфликта между ERC20Permit и Nonces
     * @dev Оба ERC20Permit и Votes (предок ERC20Votes) наследуют Nonces и переопределяют nonces().
     *      Явный override с указанием обоих предков обязателен для компиляции.
     */
    function nonces(address owner)
        public
        view
        override(ERC20Permit, Nonces)
        returns (uint256)
    {
        return super.nonces(owner);
    }
}
