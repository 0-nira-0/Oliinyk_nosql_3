// =====================================================================
// Частина 3. Запити різної складності
// Параметри винесено в перший WITH, щоб запит можна було запустити
// і в Neo4j Browser, і в cypher-shell без :param.
// =====================================================================

// Запит 1a. Фільми жанру Thriller із середнім рейтингом > 4.0 (буквально за умовою).
// Середнє рахую як sum / count: avg() накопичує похибку і для 92/23 дає 3.999999999999999.
WITH 'Thriller' AS genreName, 4.0 AS minAvg
MATCH (:Genre {name: genreName})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-(:User)
WITH m, minAvg, toFloat(sum(r.rating)) / count(r) AS avgRating, count(r) AS numRatings
WHERE avgRating > minAvg
RETURN m.title AS movie, round(avgRating, 3) AS avgRating, numRatings
ORDER BY avgRating DESC, numRatings DESC;

// Запит 1b. Те саме, але з мінімальною кількістю оцінок (100), щоб середнє було надійним.
WITH 'Thriller' AS genreName, 4.0 AS minAvg, 100 AS minRatings
MATCH (:Genre {name: genreName})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-(:User)
WITH m, minAvg, minRatings, toFloat(sum(r.rating)) / count(r) AS avgRating, count(r) AS numRatings
WHERE avgRating > minAvg AND numRatings >= minRatings
RETURN m.title AS movie, m.year AS year, round(avgRating, 3) AS avgRating, numRatings
ORDER BY avgRating DESC, numRatings DESC;

// Запит 1c. Чому потрібен поріг: по всьому датасету скільки фільмів мають avg > 4.0
// і скільки з них тримаються на кількох оцінках.
MATCH (m:Movie)<-[r:RATED]-(:User)
WITH m, toFloat(sum(r.rating)) / count(r) AS avgRating, count(r) AS numRatings
WHERE avgRating > 4.0
WITH m, avgRating, numRatings
ORDER BY numRatings, m.title
RETURN CASE
         WHEN numRatings < 10  THEN '1) < 10 оцінок'
         WHEN numRatings < 100 THEN '2) 10-99 оцінок'
         ELSE '3) >= 100 оцінок'
       END AS ratingsBucket,
       count(m) AS movies,
       min(numRatings) AS minRatings,
       collect(m.title)[0..2] AS examples
ORDER BY ratingsBucket;

// Запит 1d. Чому середнє рахую як sum / count: для фільму з сумою 92 на 23 оцінки
// вбудований avg() дає не рівно 4.0.
MATCH (m:Movie {movieId: 1076})<-[r:RATED]-(:User)
RETURN m.title AS movie, count(r) AS n, sum(r.rating) AS total,
       toString(avg(r.rating)) AS avgBuiltIn, toString(toFloat(sum(r.rating)) / count(r)) AS avgExact,
       avg(r.rating) >= 4.0 AS builtInPassesGe4, toFloat(sum(r.rating)) / count(r) >= 4.0 AS exactPassesGe4;

// Запит 2a. Користувачі, які поставили оцінку 5 більш ніж 50 фільмам (строго > 50).
MATCH (u:User)-[r:RATED]->(:Movie)
WHERE r.rating = 5
WITH u, count(r) AS fiveStars
WHERE fiveStars > 50
RETURN u.userId AS userId, u.gender AS gender, u.age AS ageGroup,
       fiveStars, COUNT { (u)-[:RATED]->() } AS totalRatings
ORDER BY fiveStars DESC, userId;

// Запит 2b. Скільки таких користувачів і скільки опинилися рівно на межі (= 50).
MATCH (u:User)-[r:RATED]->(:Movie)
WHERE r.rating = 5
WITH u, count(r) AS fiveStars
RETURN sum(CASE WHEN fiveStars > 50 THEN 1 ELSE 0 END) AS usersMoreThan50,
       sum(CASE WHEN fiveStars = 50 THEN 1 ELSE 0 END) AS usersExactly50,
       max(fiveStars) AS maxFiveStars;

// Запит 3. Фільми, які обидва користувачі (1 і 2) оцінили високо (>= 4).
WITH 1 AS userA, 2 AS userB, 4 AS minRating
MATCH (a:User {userId: userA})-[ra:RATED]->(m:Movie)<-[rb:RATED]-(b:User {userId: userB})
WHERE ra.rating >= minRating AND rb.rating >= minRating
RETURN m.title AS movie, ra.rating AS ratingUser1, rb.rating AS ratingUser2
ORDER BY ratingUser1 + ratingUser2 DESC, movie;

// Запит 4. Жанри зі стабільно високими оцінками: середнє, кількість оцінок,
// стандартне відхилення і частка оцінок 4-5. Спершу агрегую оцінки по фільму,
// потім по жанру: так ребра RATED читаються один раз, а не окремо для кожного жанру.
MATCH (m:Movie)<-[r:RATED]-(:User)
WITH m, count(r) AS n, sum(r.rating) AS s, sum(r.rating * r.rating) AS s2,
     sum(CASE WHEN r.rating >= 4 THEN 1 ELSE 0 END) AS high
MATCH (m)-[:HAS_GENRE]->(g:Genre)
WITH g, count(m) AS movies, sum(n) AS numRatings, sum(s) AS total, sum(s2) AS total2, sum(high) AS highCnt
WITH g, movies, numRatings, highCnt,
     toFloat(total) / numRatings AS avgRating, toFloat(total2) / numRatings AS meanSq
RETURN g.name AS genre, round(avgRating, 3) AS avgRating, numRatings,
       round(sqrt(meanSq - avgRating * avgRating), 3) AS stdDev,
       round(100.0 * highCnt / numRatings, 1) AS pctHigh, movies
ORDER BY avgRating DESC;

// Запит 5. Рекомендації «користувачі зі схожими смаками також дивилися» для userId = 1.
// Схожість = коефіцієнт Жаккара між множинами фільмів, оцінених на 4-5.
// Беру 30 найближчих сусідів, рекомендую їхні фільми з оцінкою 4-5, яких користувач
// ще не оцінював; бал фільму = сума схожостей сусідів, яким він сподобався.
WITH 1 AS targetId, 4 AS likeThreshold, 5 AS minShared, 30 AS k
MATCH (target:User {userId: targetId})-[r1:RATED]->(m:Movie)<-[r2:RATED]-(other:User)
WHERE r1.rating >= likeThreshold AND r2.rating >= likeThreshold
WITH target, other, likeThreshold, minShared, k, count(m) AS shared
WHERE shared >= minShared
WITH target, other, likeThreshold, k, shared,
     COUNT { (target)-[x:RATED]->() WHERE x.rating >= likeThreshold } AS targetLikes,
     COUNT { (other)-[y:RATED]->() WHERE y.rating >= likeThreshold } AS otherLikes
WITH target, other, likeThreshold, k, toFloat(shared) / (targetLikes + otherLikes - shared) AS jaccard
ORDER BY jaccard DESC, other.userId
WITH target, likeThreshold, k, collect({user: other, sim: jaccard})[0..k] AS neighbours
UNWIND neighbours AS nb
WITH target, likeThreshold, nb.user AS other, nb.sim AS sim
MATCH (other)-[r:RATED]->(rec:Movie)
WHERE r.rating >= likeThreshold AND NOT (target)-[:RATED]->(rec)
WITH rec, sum(sim) AS score, count(other) AS supporters, avg(r.rating) AS neighboursAvg
RETURN rec.title AS movie, round(score, 3) AS score, supporters, round(neighboursAvg, 2) AS neighboursAvg
ORDER BY score DESC, supporters DESC, movie
LIMIT 10;

// Запит 5b. Перевірка змісту рекомендацій: жанровий профіль того, що користувач 1 оцінив на 4-5.
MATCH (:User {userId: 1})-[r:RATED]->(m:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4
RETURN g.name AS genre, count(m) AS likedMovies
ORDER BY likedMovies DESC, genre
LIMIT 6;

// Запит 6a. Найкоротший ланцюжок між користувачами 1 і 2 через спільні фільми (до 6 ребер).
MATCH (a:User {userId: 1}), (b:User {userId: 2})
MATCH p = shortestPath((a)-[:RATED*..6]-(b))
RETURN length(p) AS pathLength,
       [n IN nodes(p) | CASE WHEN n:User THEN 'User ' + n.userId ELSE n.title END] AS chain;

// Запит 6b. Те саме для пари 1 і 2204: у них немає жодного спільного фільму.
MATCH (a:User {userId: 1}), (b:User {userId: 2204})
MATCH p = shortestPath((a)-[:RATED*..6]-(b))
RETURN length(p) AS pathLength,
       [n IN nodes(p) | CASE WHEN n:User THEN 'User ' + n.userId ELSE n.title END] AS chain,
       [r IN relationships(p) | r.rating] AS ratings;

// Запит 6c. Скільки різних найкоротших ланцюжків існує між 1 і 2204
// і скільки різних користувачів-посередників вони використовують.
MATCH (a:User {userId: 1}), (b:User {userId: 2204})
MATCH p = allShortestPaths((a)-[:RATED*..6]-(b))
RETURN length(p) AS pathLength, count(p) AS shortestPaths,
       count(DISTINCT nodes(p)[2]) AS distinctMiddleUsers;

// Запит 6d. Ланцюжок «за смаком»: лише ребра з оцінкою >= 4, той самий ліміт 6.
MATCH (a:User {userId: 1}), (b:User {userId: 2204})
MATCH p = shortestPath((a)-[:RATED*..6]-(b))
WHERE all(r IN relationships(p) WHERE r.rating >= 4)
RETURN length(p) AS pathLength,
       [n IN nodes(p) | CASE WHEN n:User THEN 'User ' + n.userId ELSE n.title END] AS chain,
       [r IN relationships(p) | r.rating] AS ratings;

// Запит 6e. Шлях для візуалізації у Neo4j Browser (повертає сам path).
MATCH (a:User {userId: 1}), (b:User {userId: 2204})
MATCH p = shortestPath((a)-[:RATED*..6]-(b))
RETURN p;
