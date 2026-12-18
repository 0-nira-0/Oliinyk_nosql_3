"""Частина 6: еквівалент запиту 5 (рекомендації) на SQL, перевірка в SQLite.

Використання:
    python part6_sql.py > outputs/part6_sql.txt
Завантажує import/*.csv у SQLite в пам'яті й виконує SQL з README.
"""
import sqlite3
import time

import pandas as pd

con = sqlite3.connect(':memory:')
for name in ('users', 'movies', 'ratings'):
    pd.read_csv(f'import/{name}.csv').to_sql(name, con, index=False)
con.execute('CREATE INDEX ratings_user ON ratings(userId, rating, movieId)')
con.execute('CREATE INDEX ratings_movie ON ratings(movieId, rating, userId)')

Q5_SQL = """
WITH params AS (SELECT 1 AS target_id, 4 AS like_threshold, 5 AS min_shared, 30 AS k),
likes AS (                                   -- оцінки 4-5
    SELECT r.userId, r.movieId FROM ratings r, params p WHERE r.rating >= p.like_threshold
),
like_counts AS (SELECT userId, COUNT(*) AS n FROM likes GROUP BY userId),
shared AS (                                  -- скільки спільних «лайків» з кожним іншим
    SELECT o.userId AS other_id, COUNT(*) AS shared
    FROM likes t
    JOIN likes o ON o.movieId = t.movieId AND o.userId <> t.userId
    WHERE t.userId = (SELECT target_id FROM params)
    GROUP BY o.userId
    HAVING COUNT(*) >= (SELECT min_shared FROM params)
),
neighbours AS (                              -- Жаккар і топ-k сусідів
    SELECT s.other_id,
           CAST(s.shared AS REAL) / (tc.n + oc.n - s.shared) AS jaccard,
           ROW_NUMBER() OVER (ORDER BY CAST(s.shared AS REAL) / (tc.n + oc.n - s.shared) DESC,
                                       s.other_id) AS rn
    FROM shared s
    JOIN like_counts oc ON oc.userId = s.other_id
    JOIN like_counts tc ON tc.userId = (SELECT target_id FROM params)
)
SELECT m.title AS movie, ROUND(SUM(n.jaccard), 3) AS score, COUNT(*) AS supporters
FROM neighbours n
JOIN likes l ON l.userId = n.other_id
JOIN movies m ON m.movieId = l.movieId
WHERE n.rn <= (SELECT k FROM params)
  AND NOT EXISTS (SELECT 1 FROM ratings seen
                  WHERE seen.userId = (SELECT target_id FROM params) AND seen.movieId = l.movieId)
GROUP BY m.movieId, m.title
ORDER BY score DESC, supporters DESC, movie
LIMIT 10
"""

print('== Запит 5 на SQL (SQLite', sqlite3.sqlite_version + ') ==')
t0 = time.perf_counter()
rows = con.execute(Q5_SQL).fetchall()
elapsed = time.perf_counter() - t0
print(pd.DataFrame(rows, columns=['movie', 'score', 'supporters']).to_string(index=False))
print(f'рядків: {len(rows)}, час: {elapsed:.2f} с')

# Запит 6 на SQL: рекурсивний обхід «користувач -> фільм -> користувач».
# Рахую лише розмір фронту на кожному кроці, щоб показати, чому повний рекурсивний CTE не масштабується.
print('\n== Запит 6: розмір проміжних результатів self-join ratings x ratings ==')
step1 = con.execute("""
    SELECT COUNT(*), COUNT(DISTINCT r2.userId)
    FROM ratings r1 JOIN ratings r2 ON r2.movieId = r1.movieId
    WHERE r1.userId = 1
""").fetchone()
print(f'крок 1 (сусіди користувача 1 через спільні фільми): рядків join = {step1[0]}, '
      f'різних користувачів = {step1[1]}')
step2 = con.execute("""
    WITH frontier AS (
        SELECT DISTINCT r2.userId FROM ratings r1 JOIN ratings r2 ON r2.movieId = r1.movieId
        WHERE r1.userId = 1
    ),
    per_movie AS (SELECT movieId, COUNT(*) AS raters FROM ratings GROUP BY movieId)
    SELECT SUM(pm.raters)
    FROM frontier f JOIN ratings r ON r.userId = f.userId JOIN per_movie pm ON pm.movieId = r.movieId
""").fetchone()
print(f'крок 2 (наступний self-join від цього фронту без дедуплікації): рядків join = {step2[0]}')
