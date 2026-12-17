CREATE TABLE chess_links (
  user_id CHAR(36) NOT NULL,
  provider VARCHAR(12) NOT NULL,
  provider_uid VARCHAR(64) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL,
  username VARCHAR(64) NOT NULL,
  verified_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id, provider),
  UNIQUE KEY ux_provider_uid (provider, provider_uid),
  CONSTRAINT fk_links_user FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE link_challenges (
  user_id CHAR(36) NOT NULL,
  provider VARCHAR(12) NOT NULL,
  username VARCHAR(64) NOT NULL,
  code VARCHAR(16) NOT NULL,
  expires_at DATETIME NOT NULL,
  PRIMARY KEY (user_id, provider),
  CONSTRAINT fk_ch_user FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE chess_unlinks (
  provider VARCHAR(12) NOT NULL,
  provider_uid VARCHAR(64) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL,
  user_id CHAR(36) NOT NULL,
  unlinked_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (provider, provider_uid),
  KEY ix_unlinks_user (user_id, provider)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
