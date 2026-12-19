# Data Base Basketball league (PostgreSQL)
# RU: База данных профессиональной баскетбольной лиги 
# ENG: Basketball League Database (PostgreSQL)

Реляционная база данных для моделирования профессиональной баскетбольной лиги (по принципу NBA): дивизионы и конференции, сезоны, команды, игроки, серии плей-офф, матчи, поматчевая статистика, травмы и дисциплинарные взыскания. Проект выполнен в рамках индивидуального домашнего задания по курсу «Базы данных» (СПбГЭТУ «ЛЭТИ», кафедра ВТ).

A relational database for modeling a professional basketball league (based on the NBA model), including divisions and conferences, seasons, teams, players, playoff series, individual games, game-by-game statistics, injuries, and disciplinary actions. This project was completed as an individual assignment for a "Databases" course (at Saint Petersburg Electrotechnical University "LETI," Department of Computer Engineering).

## Architecture and objects / Архитектура и объекты БД

Все объекты размещены в схеме "league" (СУБД PostgreSQL).
All objects are placed in scheme "league".

### Tables / Таблицы (9)
* "divisions" - справочник дивизионов и конференций ("East", "West")
* "seasons" — сезоны с датами начала и окончания
* "teams" — команды лиги с привязкой к дивизиону и буквенным кодом
* "players" — составы команд, позиции ("PG", "SG", "SF", "PF", "C"), номера, рост и дата рождения
* "playoff_series" — пары команд и раунды плей-офф
* "games" — матчи регулярного чемпионата и плей-офф
* "player_game_stats" — ассоциативная таблица статистики игроков за матч (составной PK "game_id, player_id")
* "injuries" — травмы и медицинские статусы ("Out", "Day-to-Day", "Recovered")
* "disciplinary_actions" — штрафы и сроки дисквалификаций

### Views / Представления (3)
* "v_game_results" — расчёт итогового счёта матча и победителя на основе "player_game_stats" (без дублирования счёта в "games")
* "v_standings" — турнирная таблица регулярного чемпионата ("games_played", "wins", "losses", "win_pct", "point_diff")
* "v_player_season_stats" — средние показатели за сезон и индекс эффективности ("avg_eff")

### Triggers / Триггеры (2)
* "trg_validate_player_game_stats" ("fn_validate_player_game_stats") — проверка принадлежности игрока к командам матча, активных травм (кроме "Day-to-Day") и дисквалификаций на дату игры
* "trg_validate_game_schedule" ("fn_validate_game_schedule") — проверка попадания даты матча в рамки сезона и соответствия команд/сезона серии плей-офф

### Funcs / Хранимые функции (2)
* "get_team_roster_status(p_team_abbr, p_check_date)" — заявка команды на дату со статусом допуска и причиной
* "get_series_standings(p_season_label)" — счёт побед и лидер в сериях плей-офф выбранного сезона

## Data Integrity and 3NF / Целостность данных и 3НФ

* Модель приведена к 3НФ; производные метрики (счёт матча, таблицы, серии) вычисляются динамически через "VIEW" и функции.
* Используются "PRIMARY KEY", "FOREIGN KEY" (с политиками "RESTRICT", "CASCADE", "SET NULL"), "UNIQUE" (включая составной "(team_id, jersey_number)" в "players") и "CHECK".

## Apply / Развёртывание и работа

Инструменты: PostgreSQL (например, Postgres.app), DBeaver Community.

1. Создать базу и применить SQL-скрипты из репозитория (схема "league", таблицы, ограничения, представления, функции, триггеры, тестовые данные).
2. Примеры проверочных сценариев:
   * ранжирование команд в конференциях через "v_standings";
   * отбор лидеров сезона по "avg_eff" через "v_player_season_stats";
   * проверка заявки команды через "get_team_roster_status('BOS', DATE '2026-11-28')";
   * мониторинг плей-офф через "get_series_standings('2025-26')" и "v_game_results";
   * проверка срабатывания триггеров при вставке травмированного игрока или матча вне календаря сезона.

## Recovery / Резервное копирование и восстановление

Используется логическое резервное копирование через "pg_dump" и "pg_restore":

* **Custom ("-F c")** — сжатый бинарный архив для оперативного и выборочного восстановления:
  """bash
  pg_dump -U postgres -h localhost -F c -b -v -f basketball_backup.dump basketball
  createdb -U postgres -h localhost basketball_restore
  pg_restore -U postgres -h localhost -d basketball_restore -v basketball_backup.dump
  """
* **Plain SQL ("-F p --inserts")** — текстовый дамп со структурой и командами "INSERT" для аудита и переноса:
  """bash
  pg_dump -U postgres -h localhost -F p --inserts -n league -f basketball_full.sql basketball
  """
