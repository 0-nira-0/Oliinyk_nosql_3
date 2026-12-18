// =====================================================================
// Частина 4. Виявлення супервузлів
// COUNT { (n)--() } у Neo4j 5 читає ступінь вузла зі сховища, не обходячи ребра
// (size((n)--()) з лекції в Neo4j 5 вже не підтримується).
// =====================================================================

// Крок 1. Вузли з аномально великою кількістю ребер (топ-20 по всьому графу)
MATCH (n)
WITH n, COUNT { (n)--() } AS degree
WHERE degree > 1000
RETURN labels(n)[0] AS label,
       coalesce(n.title, n.name, 'User ' + toString(n.userId)) AS node,
       degree
ORDER BY degree DESC
LIMIT 20;

// Крок 2. Розподіл ступенів окремо для кожного лейбла
MATCH (n)
WITH labels(n)[0] AS label, COUNT { (n)--() } AS degree
RETURN label,
       count(*) AS nodes,
       min(degree) AS minDegree,
       percentileDisc(degree, 0.5) AS medianDegree,
       round(avg(degree), 1) AS avgDegree,
       percentileDisc(degree, 0.99) AS p99Degree,
       max(degree) AS maxDegree
ORDER BY maxDegree DESC;

// Крок 3a. Топ-10 користувачів за кількістю оцінок
MATCH (u:User)
RETURN u.userId AS userId, u.gender AS gender, u.age AS ageGroup,
       COUNT { (u)-[:RATED]->() } AS ratings
ORDER BY ratings DESC, userId
LIMIT 10;

// Крок 3b. Топ-10 фільмів за кількістю оцінок
MATCH (m:Movie)
RETURN m.title AS movie, COUNT { (m)<-[:RATED]-() } AS ratings
ORDER BY ratings DESC, movie
LIMIT 10;

// Крок 3c. Усі жанри: пряма кількість ребер HAS_GENRE, частка від усіх фільмів
// і скільки ребер RATED стоїть за жанром (що реально обійде запит «жанр -> фільми -> оцінки»)
MATCH (m:Movie)
WITH count(m) AS totalMovies
MATCH (g:Genre)<-[:HAS_GENRE]-(m:Movie)
WITH g, totalMovies, count(m) AS movies, sum(COUNT { (m)<-[:RATED]-() }) AS ratingsBehind
RETURN g.name AS genre, movies AS hasGenreEdges,
       round(100.0 * movies / totalMovies, 1) AS pctOfAllMovies,
       ratingsBehind
ORDER BY movies DESC;

// Крок 4. Скільки вузлів кожного лейбла мають ступінь у 10+ разів вищий за медіану свого лейбла
MATCH (n)
WITH labels(n)[0] AS label, COUNT { (n)--() } AS degree
WITH label, collect(degree) AS degrees, percentileDisc(degree, 0.5) AS median
UNWIND degrees AS d
WITH label, median, d
WHERE d >= 10 * median
RETURN label, median, count(*) AS nodesAbove10xMedian, min(d) AS fromDegree, max(d) AS toDegree
ORDER BY label;

// Крок 5a. Той самий індекс, різні вузли: популярний фільм (3428 оцінок)
PROFILE
MATCH (m:Movie {movieId: 2858})<-[r:RATED]-(u:User)
WHERE r.rating = 5 AND u.gender = 'F'
RETURN m.title AS movie, count(u) AS femaleFiveStars;

// Крок 5b. Той самий запит для фільму з невеликою кількістю оцінок
PROFILE
MATCH (m:Movie {movieId: 3849})<-[r:RATED]-(u:User)
WHERE r.rating = 5 AND u.gender = 'F'
RETURN m.title AS movie, count(u) AS femaleFiveStars;

// Крок 5c. Через жанровий вузол: Drama (найбільший жанр)
PROFILE
MATCH (g:Genre {name: 'Drama'})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-(:User)
RETURN g.name AS genre, round(toFloat(sum(r.rating)) / count(r), 3) AS avgRating, count(r) AS ratings;

// Крок 5d. Те саме для Film-Noir (найменший жанр)
PROFILE
MATCH (g:Genre {name: 'Film-Noir'})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-(:User)
RETURN g.name AS genre, round(toFloat(sum(r.rating)) / count(r), 3) AS avgRating, count(r) AS ratings;

// =====================================================================
// Стратегія 3 з лекції: денормалізація агрегатів у вузлах Movie та Genre.
// Пишу батчами через apoc.periodic.iterate, потім порівнюю PROFILE.
// =====================================================================

// Крок 6a. Агрегати оцінок на кожному фільмі
CALL apoc.periodic.iterate(
  "MATCH (m:Movie) RETURN m",
  "OPTIONAL MATCH (m)<-[r:RATED]-()
   WITH m, count(r) AS n, sum(r.rating) AS s
   SET m.ratingCount = n, m.ratingSum = s",
  {batchSize: 500, parallel: false}
)
YIELD batches, total, failedOperations
RETURN batches, total, failedOperations;

// Крок 6b. Агрегати на кожному жанрі (з уже порахованих полів фільмів)
MATCH (g:Genre)<-[:HAS_GENRE]-(m:Movie)
WITH g, count(m) AS movies, sum(m.ratingCount) AS n, sum(m.ratingSum) AS s
SET g.movieCount = movies, g.ratingCount = n, g.ratingSum = s
RETURN count(g) AS genresUpdated;

// Крок 6c. Drama через денормалізовані поля: читаємо 1 вузол замість 354 529 ребер
PROFILE
MATCH (g:Genre {name: 'Drama'})
RETURN g.name AS genre, round(toFloat(g.ratingSum) / g.ratingCount, 3) AS avgRating, g.ratingCount AS ratings;

// Крок 6d. Запит 1b частини 3 через поля фільмів (без обходу RATED) — результат має збігтися: 51 фільм
PROFILE
MATCH (:Genre {name: 'Thriller'})<-[:HAS_GENRE]-(m:Movie)
WHERE m.ratingCount >= 100 AND toFloat(m.ratingSum) / m.ratingCount > 4.0
RETURN count(m) AS movies;

// Крок 6e. Для порівняння: той самий підрахунок по ребрах RATED
PROFILE
MATCH (:Genre {name: 'Thriller'})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-(:User)
WITH m, count(r) AS n, sum(r.rating) AS s
WHERE n >= 100 AND toFloat(s) / n > 4.0
RETURN count(m) AS movies;

// Крок 7. Прибираю денормалізовані поля, щоб граф знову відповідав схемі з частини 1
// (у реальній системі їх лишили б і оновлювали при кожній новій оцінці).
MATCH (m:Movie)
REMOVE m.ratingCount, m.ratingSum
RETURN count(m) AS moviesCleaned;

MATCH (g:Genre)
REMOVE g.movieCount, g.ratingCount, g.ratingSum
RETURN count(g) AS genresCleaned;

// Крок 8. Оцінка Стратегії 1/2 (вузли-агрегатори за часом) для жанру Drama:
// на скільки фільмів розпався б вузол, якби між Movie і Genre стояв вузол «жанр + десятиліття»
MATCH (m:Movie)-[:HAS_GENRE]->(:Genre {name: 'Drama'})
RETURN m.year / 10 * 10 AS decade, count(m) AS dramaMovies
ORDER BY decade;
