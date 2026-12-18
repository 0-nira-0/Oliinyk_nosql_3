// =====================================================================
// Частина 2. Завантаження MovieLens 1M у Neo4j
// Скрипт ідемпотентний: повторний запуск не створює дублікатів.
// =====================================================================

// 0. Обмеження унікальності. Кожне з них автоматично створює range-індекс,
//    тому MERGE по ключу шукає вузол через індекс, а не скануванням лейбла.
CREATE CONSTRAINT user_id_unique IF NOT EXISTS
FOR (u:User) REQUIRE u.userId IS UNIQUE;

CREATE CONSTRAINT movie_id_unique IF NOT EXISTS
FOR (m:Movie) REQUIRE m.movieId IS UNIQUE;

CREATE CONSTRAINT genre_name_unique IF NOT EXISTS
FOR (g:Genre) REQUIRE g.name IS UNIQUE;

// Додатковий range-індекс за роком випуску (фільтри «фільми 90-х»)
CREATE INDEX movie_year_idx IF NOT EXISTS
FOR (m:Movie) ON (m.year);

// Чекаємо, поки всі індекси перейдуть у стан ONLINE
CALL db.awaitIndexes(300);

// 1. Користувачі
LOAD CSV WITH HEADERS FROM 'file:///users.csv' AS row
MERGE (u:User {userId: toInteger(row.userId)})
SET u.gender     = row.gender,
    u.age        = toInteger(row.age),
    u.occupation = toInteger(row.occupation);

// 2. Фільми: рік вирізаємо з кінця назви "Title (1995)"
LOAD CSV WITH HEADERS FROM 'file:///movies.csv' AS row
WITH row, trim(row.title) AS title
MERGE (m:Movie {movieId: toInteger(row.movieId)})
SET m.title = title,
    m.year  = toInteger(substring(title, size(title) - 5, 4));

// 3. Жанри та ребра HAS_GENRE: рядок "Animation|Children's|Comedy" -> 3 ребра
LOAD CSV WITH HEADERS FROM 'file:///movies.csv' AS row
MATCH (m:Movie {movieId: toInteger(row.movieId)})
UNWIND split(row.genres, '|') AS genreName
MERGE (g:Genre {name: genreName})
MERGE (m)-[:HAS_GENRE]->(g);

// 4. Оцінки: 1 000 209 ребер RATED батчами по 10 000 рядків
CALL apoc.periodic.iterate(
  "LOAD CSV WITH HEADERS FROM 'file:///ratings.csv' AS row RETURN row",
  "MATCH (u:User  {userId:  toInteger(row.userId)})
   MATCH (m:Movie {movieId: toInteger(row.movieId)})
   MERGE (u)-[r:RATED]->(m)
   SET r.rating    = toInteger(row.rating),
       r.timestamp = toInteger(row.timestamp)",
  {batchSize: 10000, parallel: false}
)
YIELD batches, total, committedOperations, failedOperations, failedBatches, errorMessages
RETURN batches, total, committedOperations, failedOperations, failedBatches, errorMessages;

// =====================================================================
// Перевірка результату
// =====================================================================

// 5. Кількість вузлів і ребер (очікується 6040 / 3883 / 1 000 209)
MATCH (u:User) RETURN count(u) AS users;
MATCH (m:Movie) RETURN count(m) AS movies;
MATCH ()-[r:RATED]->() RETURN count(r) AS ratings;
MATCH (g:Genre) RETURN count(g) AS genres;
MATCH ()-[h:HAS_GENRE]->() RETURN count(h) AS hasGenre;

// 6. Список жанрів з кількістю фільмів (Children's з апострофом має бути на місці)
MATCH (g:Genre)<-[:HAS_GENRE]-(m:Movie)
RETURN g.name AS genre, count(m) AS movies
ORDER BY movies DESC;

// 7. Немає дублікатів: жодна пара (User, Movie) не має двох ребер RATED
MATCH (u:User)-[r:RATED]->(m:Movie)
WITH u, m, count(r) AS c
WHERE c > 1
RETURN count(*) AS duplicatedPairs;

// 8. Типи та діапазони властивостей
MATCH (m:Movie)
RETURN count(m.year) AS moviesWithYear, min(m.year) AS minYear, max(m.year) AS maxYear;

MATCH ()-[r:RATED]->()
RETURN r.rating AS rating, count(*) AS cnt,
       valueType(r.rating) AS ratingType, valueType(r.timestamp) AS timestampType
ORDER BY rating;

MATCH ()-[r:RATED]->()
RETURN datetime({epochSeconds: min(r.timestamp)}) AS firstRating,
       datetime({epochSeconds: max(r.timestamp)}) AS lastRating;

// 9. Кодування Latin-1 -> UTF-8 збереглося
MATCH (m:Movie) WHERE m.movieId IN [73, 570, 1117]
RETURN m.movieId AS movieId, m.title AS title, m.year AS year
ORDER BY movieId;

// 10. Стан індексів і обмежень
SHOW INDEXES YIELD name, type, entityType, labelsOrTypes, properties, state
WHERE type <> 'LOOKUP'
RETURN name, type, entityType, labelsOrTypes, properties, state
ORDER BY name;
