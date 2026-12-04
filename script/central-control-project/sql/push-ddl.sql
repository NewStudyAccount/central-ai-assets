-- =====================================================================
-- APP 推送功能 DDL（Oracle）
-- 依据：docs/app_push/app-push-design.md §4.3 / §8.1~8.3
--
-- 三张表分工：
--   HUB_PUSH_TD_DEVICE       设备名录（谁能收）—— 跨消息存在的长期状态，upsert
--   HUB_PUSH_TF_PUSH_TASK    推送作业单（推到哪一步）—— 每条消息 1 行，插 1 次 + 多次 update
--   HUB_PUSH_TF_PUSH_RECORD  每批回单（每批结果如何）—— 每批 1 行，只插不改
--
-- 约定：
--   * 命名沿用 TD（主数据）/ TF（事务表）前缀，Oracle 标识符 ≤ 30 字符
--   * 审计字段与 CentralMetaObjectHandler 一致：无 CREATE_BY / UPDATE_BY
--   * 唯一键为 REGISTRATION_ID 单列（不是 (ACCOUNT_ID, REGISTRATION_ID) 复合键）
--   * 不建外键；不往 HUB_MSG_TF_MESSAGE 加任何推送列
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. 设备名录
-- ---------------------------------------------------------------------
CREATE TABLE HUB_PUSH_TD_DEVICE (
    ID                      NUMBER(19)      NOT NULL,
    ACCOUNT_ID              NUMBER(19),                     -- 绑定主体（App 账号 ID，不是 userId）
    USER_ID                 NUMBER(19),                     -- 系统用户 ID，冗余便于排查
    ORG_ID                  NUMBER(19),                     -- 机构 ID，冗余（机构踢人批量解绑依据）
    ORG_CODE                VARCHAR2(32),                   -- 机构编码
    REGISTRATION_ID         VARCHAR2(128)   NOT NULL,       -- 极光注册 ID，唯一键
    DEVICE_ID               VARCHAR2(128),                  -- 客户端设备标识
    PLATFORM                VARCHAR2(16),                   -- android / ios / harmony
    APP_CODE                VARCHAR2(32),                   -- 应用编码（服务端由 appId 映射）
    APP_VERSION             VARCHAR2(32),                   -- 客户端版本
    TOKEN_HASH              VARCHAR2(64),                   -- pmph_token 的 SHA-256，可空（纯诊断）
    STATUS                  NUMBER(1)       DEFAULT 1,      -- 1 有效 / 0 失效
    BIND_TIME               DATE,                           -- 绑定时间
    UNBIND_TIME             DATE,                           -- 解绑时间
    LAST_ACTIVE_TIME        DATE,                           -- 天精度：最近一次客户端信号（bind upsert 写）
    LAST_PUSH_SUCCESS_TIME  DATE,                           -- 天精度：最近一次服务端确认推通（成功批次回写，可空）
    CREATED_ID              NUMBER(19),
    CREATED_NAME            VARCHAR2(64),
    CREATED_TIME            DATE,
    UPDATED_ID              NUMBER(19),
    UPDATED_NAME            VARCHAR2(64),
    UPDATED_TIME            DATE,
    DELETED                 NUMBER(1)       DEFAULT 0,
    DELETED_TIME            DATE,
    CONSTRAINT PK_PUSH_TD_DEVICE PRIMARY KEY (ID)
);

COMMENT ON TABLE  HUB_PUSH_TD_DEVICE IS '推送设备名录';
COMMENT ON COLUMN HUB_PUSH_TD_DEVICE.ACCOUNT_ID            IS '绑定主体 App 账号 ID';
COMMENT ON COLUMN HUB_PUSH_TD_DEVICE.REGISTRATION_ID        IS '极光注册 ID（唯一键）';
COMMENT ON COLUMN HUB_PUSH_TD_DEVICE.LAST_PUSH_SUCCESS_TIME IS '最近一次服务端确认推通时间（成功批次按天回写）';

CREATE UNIQUE INDEX UK_PUSH_DEVICE_REGID   ON HUB_PUSH_TD_DEVICE (REGISTRATION_ID);
CREATE INDEX IDX_PUSH_DEVICE_ACCOUNT ON HUB_PUSH_TD_DEVICE (ACCOUNT_ID, STATUS);
CREATE INDEX IDX_PUSH_DEVICE_TOKEN   ON HUB_PUSH_TD_DEVICE (TOKEN_HASH);
CREATE INDEX IDX_PUSH_DEVICE_ORG     ON HUB_PUSH_TD_DEVICE (ORG_ID, STATUS);
CREATE INDEX IDX_PUSH_DEVICE_ACTIVE  ON HUB_PUSH_TD_DEVICE (STATUS, LAST_ACTIVE_TIME);

-- ---------------------------------------------------------------------
-- 2. 推送作业单
-- ---------------------------------------------------------------------
CREATE TABLE HUB_PUSH_TF_PUSH_TASK (
    ID                NUMBER(19)      NOT NULL,
    MESSAGE_ID        NUMBER(19),                     -- 关联消息（三域统一体现）
    SOURCE_SYSTEM     VARCHAR2(32),                   -- 来源 appCode（不是枚举 code）
    MSG_TYPE          VARCHAR2(32),                   -- 消息类型（快照）
    BIZ_TYPE          VARCHAR2(32),                   -- 业务类型（快照）
    TASK_TYPE         VARCHAR2(16),                   -- EVENT（投递触发）/ BROADCAST（纯推送）
    TITLE             VARCHAR2(512),                  -- 标题快照
    STATUS            VARCHAR2(16),                   -- INIT/RUNNING/SUCCESS/PART_FAIL/FAIL/CANCELLED
    TOTAL_COUNT       NUMBER(19)      DEFAULT 0,
    SUCCESS_COUNT     NUMBER(19)      DEFAULT 0,      -- 只记首次尝试（重试不累加）
    FAIL_COUNT        NUMBER(19)      DEFAULT 0,      -- 只记首次尝试
    CURSOR_ID         NUMBER(19),                     -- 广播断点游标
    OPERATOR_ID       NUMBER(19),                     -- 操作人
    OPERATOR_NAME     VARCHAR2(64),
    START_TIME        DATE,
    END_TIME          DATE,
    PAYLOAD           CLOB,                           -- 事件载荷快照（JSON，补偿重投用；BY_MESSAGE/BY_ACCOUNT 均存）
    CREATED_ID        NUMBER(19),
    CREATED_NAME      VARCHAR2(64),
    CREATED_TIME      DATE,
    UPDATED_ID        NUMBER(19),
    UPDATED_NAME      VARCHAR2(64),
    UPDATED_TIME      DATE,
    DELETED           NUMBER(1)       DEFAULT 0,
    DELETED_TIME      DATE,
    CONSTRAINT PK_PUSH_TF_PUSH_TASK PRIMARY KEY (ID)
);

COMMENT ON TABLE HUB_PUSH_TF_PUSH_TASK IS '推送作业单';

CREATE INDEX IDX_PUSH_TASK_STATUS ON HUB_PUSH_TF_PUSH_TASK (STATUS, CREATED_TIME);
CREATE INDEX IDX_PUSH_TASK_MSG    ON HUB_PUSH_TF_PUSH_TASK (MESSAGE_ID);

-- ---------------------------------------------------------------------
-- 3. 每批回单（只插不改）
-- ---------------------------------------------------------------------
CREATE TABLE HUB_PUSH_TF_PUSH_RECORD (
    ID                NUMBER(19)      NOT NULL,
    TASK_ID           NUMBER(19),                     -- 关联任务
    BATCH_NO          NUMBER(9),                      -- 批次号（重试递增，兼作幂等键）
    DEVICE_COUNT      NUMBER(9),                      -- 本批设备数
    SENDNO            NUMBER(19),                     -- 传给极光的 sendno（与响应配对）
    VENDOR_MSG_ID     VARCHAR2(64),                   -- 极光 msg_id
    STATUS            VARCHAR2(16),                   -- SUCCESS / FAIL / PART_INVALID
    INVALID_COUNT     NUMBER(9)       DEFAULT 0,      -- 厂商判定本批无效目标数（仅统计，不驱动失效）
    ERROR_CODE        VARCHAR2(32),                   -- 失败原因（含极光错误码）
    ERROR_MSG         VARCHAR2(512),
    SEND_TIME         DATE,                           -- 发送时间
    CREATED_ID        NUMBER(19),
    CREATED_NAME      VARCHAR2(64),
    CREATED_TIME      DATE,
    UPDATED_ID        NUMBER(19),
    UPDATED_NAME      VARCHAR2(64),
    UPDATED_TIME      DATE,
    DELETED           NUMBER(1)       DEFAULT 0,
    DELETED_TIME      DATE,
    CONSTRAINT PK_PUSH_TF_PUSH_RECORD PRIMARY KEY (ID)
);

COMMENT ON TABLE HUB_PUSH_TF_PUSH_RECORD IS '推送每批回单（只插不改）';

-- (TASK_ID, BATCH_NO) 唯一：续发时防重复推同一批
CREATE UNIQUE INDEX UK_PUSH_RECORD_TASK_BATCH ON HUB_PUSH_TF_PUSH_RECORD (TASK_ID, BATCH_NO);
CREATE INDEX IDX_PUSH_RECORD_SEND_TIME ON HUB_PUSH_TF_PUSH_RECORD (SEND_TIME);
