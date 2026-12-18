// =====================================================================
// Частина 5. Графові алгоритми через GDS (додаткова)
// Кроки 1, 2 і очищення взято з умови без змін; мій код — кроки 3+.
// =====================================================================

// ---------------------------------------------------------------------
// 5.1. PageRank на графі фільмів
// ---------------------------------------------------------------------

// Крок 1: матеріалізуємо ребра фільм-фільм через спільних користувачів
MATCH (m1:Movie)<-[r1:RATED]-(u:User)-[r2:RATED]->(m2:Movie)
WHERE r1.rating >= 4 AND r2.rating >= 4 AND id(m1) < id(m2)
WITH m1, m2, count(u) AS weight
WHERE size([(m1)<-[:RATED]-() | 1]) > 20
  AND size([(m2)<-[:RATED]-() | 1]) > 20
WITH m1, m2, weight
ORDER BY weight DESC
LIMIT 50000
MERGE (m1)-[co:CO_RATED]-(m2)
SET co.weight = weight;

// Крок 2: створюємо проєкцію на основі матеріалізованих ребер
CALL gds.graph.project(
  'movieGraph',
  'Movie',
  { CO_RATED: { orientation: 'UNDIRECTED', properties: 'weight' } }
)
YIELD graphName, nodeCount, relationshipCount;

// Крок 3a. Скільки фільмів реально мають ребра CO_RATED і який діапазон ваг
MATCH (m:Movie)-[co:CO_RATED]-()
WITH m, count(co) AS coDegree, sum(co.weight) AS coWeight
RETURN count(m) AS moviesWithEdges, min(coDegree) AS minCoDegree,
       percentileDisc(coDegree, 0.5) AS medianCoDegree, max(coDegree) AS maxCoDegree;

MATCH ()-[co:CO_RATED]->()
RETURN count(co) AS coRatedEdges, min(co.weight) AS minWeight, max(co.weight) AS maxWeight;

// Крок 3b. Збіжність і розподіл PageRank (режим stats)
CALL gds.pageRank.stats('movieGraph', {
  relationshipWeightProperty: 'weight', dampingFactor: 0.85, maxIterations: 100
})
YIELD ranIterations, didConverge, centralityDistribution
RETURN ranIterations, didConverge,
       round(centralityDistribution.min, 4) AS minScore,
       round(centralityDistribution.mean, 4) AS meanScore,
       round(centralityDistribution.max, 4) AS maxScore;

// Крок 3c. Топ-15 фільмів за зваженим PageRank поруч із їхньою популярністю:
// popularityRank = місце фільму за кількістю оцінок серед усіх 3883 фільмів.
CALL gds.pageRank.stream('movieGraph', {
  relationshipWeightProperty: 'weight', dampingFactor: 0.85, maxIterations: 100
})
YIELD nodeId, score
WITH gds.util.asNode(nodeId) AS m, score
ORDER BY score DESC
LIMIT 15
WITH m, score, COUNT { (m)<-[:RATED]-() } AS ratings,
     COUNT { (m)<-[r:RATED]-() WHERE r.rating >= 4 } AS highRatings
RETURN m.title AS movie, round(score, 3) AS pageRank, ratings,
       COUNT { MATCH (x:Movie) WHERE COUNT { (x)<-[:RATED]-() } > ratings } + 1 AS popularityRank,
       round(100.0 * highRatings / ratings, 1) AS pctHigh,
       COUNT { (m)-[:CO_RATED]-() } AS coDegree
ORDER BY pageRank DESC;

// Крок 3d. Наскільки PageRank збігається з простою популярністю:
// перетин топ-50 за PageRank і топ-50 за кількістю оцінок 4-5.
CALL gds.pageRank.stream('movieGraph', {
  relationshipWeightProperty: 'weight', dampingFactor: 0.85, maxIterations: 100
})
YIELD nodeId, score
WITH gds.util.asNode(nodeId) AS m, score
ORDER BY score DESC
LIMIT 50
WITH collect(m) AS topPR
MATCH (m:Movie)
WITH topPR, m, COUNT { (m)<-[r:RATED]-() WHERE r.rating >= 4 } AS highRatings
ORDER BY highRatings DESC
LIMIT 50
WITH topPR, collect(m) AS topHigh
RETURN size([m IN topPR WHERE m IN topHigh]) AS overlapOf50,
       [m IN topPR WHERE NOT m IN topHigh | m.title][0..8] AS onlyInPageRank,
       [m IN topHigh WHERE NOT m IN topPR | m.title][0..8] AS onlyInHighRatings;

// Крок 3e. Фільми, у яких PageRank найбільше випереджає популярність
// (серед фільмів з ребрами CO_RATED): «центральні» для фанатів, хоча оцінок не найбільше.
CALL gds.pageRank.stream('movieGraph', {
  relationshipWeightProperty: 'weight', dampingFactor: 0.85, maxIterations: 100
})
YIELD nodeId, score
WITH gds.util.asNode(nodeId) AS m, score
WHERE COUNT { (m)-[:CO_RATED]-() } > 0
WITH m, score ORDER BY score DESC
WITH collect({m: m, score: score}) AS ranked
UNWIND range(0, 99) AS i
WITH ranked[i].m AS m, ranked[i].score AS score, i + 1 AS pageRankRank
WITH m, score, pageRankRank, COUNT { (m)<-[:RATED]-() } AS ratings
WITH m, score, pageRankRank, ratings,
     COUNT { MATCH (x:Movie) WHERE COUNT { (x)<-[:RATED]-() } > ratings } + 1 AS popularityRank
RETURN m.title AS movie, pageRankRank, popularityRank, ratings, round(score, 3) AS pageRank
ORDER BY popularityRank - pageRankRank DESC
LIMIT 10;

// Крок 3f. Візуалізація для Neo4j Browser (screenshots/part5_pagerank_graph.png)
// топ-12 фільмів і найсильніші ребра CO_RATED між ними
CALL gds.pageRank.stream('movieGraph', {relationshipWeightProperty: 'weight', dampingFactor: 0.85, maxIterations: 100})
YIELD nodeId, score
WITH gds.util.asNode(nodeId) AS m, score ORDER BY score DESC LIMIT 12
WITH collect(m) AS top
UNWIND top AS a
MATCH (a)-[c:CO_RATED]->(b) WHERE b IN top AND c.weight >= 1000
RETURN a, c, b;

// Крок 4: видаляємо проєкцію та тимчасові ребра
CALL gds.graph.drop('movieGraph');
MATCH ()-[co:CO_RATED]-() DELETE co;

// ---------------------------------------------------------------------
// 5.2. Виявлення спільнот (Louvain)
// ---------------------------------------------------------------------

// Крок 1: матеріалізуємо ребра користувач-користувач через спільні фільми
// Поріг підвищено з >= 4 до = 5, як дозволяє умова: з >= 4 запит упирається
// в ліміт пам'яті транзакції 1.4 GiB (див. outputs/part5_similar_ge4_error.txt).
MATCH (u1:User)-[r1:RATED]->(m:Movie)<-[r2:RATED]-(u2:User)
WHERE r1.rating = 5 AND r2.rating = 5 AND id(u1) < id(u2)
WITH u1, u2, count(m) AS weight
WITH u1, u2, weight
ORDER BY weight DESC
LIMIT 50000
MERGE (u1)-[sim:SIMILAR]-(u2)
SET sim.weight = weight;

// Крок 2: створюємо проєкцію
CALL gds.graph.project(
  'userSimilarity',
  'User',
  { SIMILAR: { orientation: 'UNDIRECTED', properties: 'weight' } }
)
YIELD graphName, nodeCount, relationshipCount;

// Крок 3a. Хто взагалі потрапив у граф схожості: LIMIT 50000 бере найсильніші пари,
// а це переважно користувачі з дуже великою кількістю оцінок.
MATCH (u:User)
WITH u, COUNT { (u)-[:SIMILAR]-() } AS simDegree, COUNT { (u)-[:RATED]->() } AS ratings
RETURN simDegree > 0 AS inSimilarityGraph, count(u) AS users,
       percentileDisc(ratings, 0.5) AS medianRatings, min(ratings) AS minRatings
ORDER BY inSimilarityGraph DESC;

MATCH ()-[s:SIMILAR]->()
RETURN count(s) AS similarEdges, min(s.weight) AS minWeight,
       percentileDisc(s.weight, 0.5) AS medianWeight, max(s.weight) AS maxWeight;

// Крок 3b. Louvain: записую номер спільноти у властивість community
// (concurrency: 1 — щоб результат відтворювався між запусками).
CALL gds.louvain.write('userSimilarity', {
  relationshipWeightProperty: 'weight', writeProperty: 'community', concurrency: 1
})
YIELD communityCount, modularity, ranLevels, nodePropertiesWritten
RETURN communityCount, round(modularity, 4) AS modularity, ranLevels, nodePropertiesWritten;

// Крок 3c. Розподіл розмірів спільнот: окремо одиночки (користувачі без ребер SIMILAR)
MATCH (u:User)
WITH u.community AS community, count(u) AS size
WITH community, size,
     CASE WHEN size = 1 THEN '1) одиночки'
          WHEN size < 10 THEN '2) 2-9'
          WHEN size < 100 THEN '3) 10-99'
          ELSE '4) 100+' END AS sizeBucket
RETURN sizeBucket, count(community) AS communities, sum(size) AS users
ORDER BY sizeBucket;

// Крок 3d. 10 найбільших спільнот: розмір і демографія
MATCH (u:User)
WITH u.community AS community, count(u) AS size,
     round(100.0 * sum(CASE WHEN u.gender = 'F' THEN 1 ELSE 0 END) / count(u), 1) AS pctFemale,
     percentileDisc(u.age, 0.5) AS medianAgeGroup,
     percentileDisc(COUNT { (u)-[:RATED]->() }, 0.5) AS medianRatings
WHERE size > 1
RETURN community, size, pctFemale, medianAgeGroup, medianRatings
ORDER BY size DESC, community
LIMIT 10;

// Крок 4a. Три найпопулярніші жанри кожної з 10 найбільших спільнот
// (кількість оцінок 4-5 у фільмах жанру від учасників спільноти)
MATCH (u:User)
WITH u.community AS community, count(u) AS size
WHERE size > 1
WITH community, size ORDER BY size DESC, community LIMIT 10
MATCH (u:User {community: community})-[r:RATED]->(m:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4
WITH community, size, g.name AS genre, count(*) AS likes
ORDER BY community, likes DESC
WITH community, size, collect(genre + ' (' + likes + ')')[0..3] AS top3Genres
RETURN community, size, top3Genres
ORDER BY size DESC, community;

// Крок 4b. Те саме, але з поправкою на загальну популярність жанру (lift):
// частка жанру в лайках спільноти / частка жанру в усіх лайках датасету.
// Drama і Comedy в абсолютних числах перемагають скрізь, lift показує, чим спільнота відрізняється.
MATCH (:User)-[r:RATED]->(:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4
WITH g.name AS genre, count(*) AS likes
WITH collect({genre: genre, likes: likes}) AS globalRows, sum(likes) AS globalTotal
MATCH (u:User)
WITH globalRows, globalTotal, u.community AS community, count(u) AS size
WHERE size > 1
WITH globalRows, globalTotal, community, size ORDER BY size DESC, community LIMIT 10
MATCH (u:User {community: community})-[r:RATED]->(m:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4
WITH globalRows, globalTotal, community, size, g.name AS genre, count(*) AS likes
WITH globalRows, globalTotal, community, size, collect({genre: genre, likes: likes}) AS rows, sum(likes) AS total
UNWIND rows AS row
WITH community, size, row.genre AS genre,
     (toFloat(row.likes) / total) /
     (toFloat([x IN globalRows WHERE x.genre = row.genre][0].likes) / globalTotal) AS lift,
     row.likes AS likes
WHERE likes >= 30
WITH community, size, genre, lift ORDER BY community, lift DESC
WITH community, size, collect(genre + ' x' + toString(round(lift, 2)))[0..3] AS top3ByLift
RETURN community, size, top3ByLift
ORDER BY size DESC, community;

// Крок 4c. Найулюбленіші фільми найбільших спільнот (для перевірки «на око»)
MATCH (u:User)
WITH u.community AS community, count(u) AS size
WHERE size > 1
WITH community, size ORDER BY size DESC, community LIMIT 4
MATCH (u:User {community: community})-[r:RATED]->(m:Movie)
WHERE r.rating >= 4
WITH community, size, m, count(*) AS likes
ORDER BY community, likes DESC, m.title
WITH community, size, collect(m.title + ' (' + likes + ')')[0..5] AS topMovies
RETURN community, size, topMovies
ORDER BY size DESC;

// Крок 4d. Візуалізація спільнот (screenshots/part5_louvain_graph.png).
// Віртуальні вузли APOC отримують лейбл Community_<id>, тож Browser фарбує їх за спільнотою.
// по 10 найзв'язніших користувачів з кожної з 4 спільнот, по 3 найсильніші ребра SIMILAR
MATCH (u:User) WITH u.community AS c, count(*) AS size WHERE size > 1
MATCH (u:User {community: c})
WITH c, u, COUNT { (u)-[:SIMILAR]-() } AS d ORDER BY c, d DESC
WITH c, collect(u)[0..10] AS members
UNWIND members AS u
WITH collect(u) AS sample
WITH sample, apoc.map.fromLists([x IN sample | toString(x.userId)],
     [x IN sample | apoc.create.vNode(['Community_' + x.community], {userId: x.userId, community: x.community})]) AS vm
UNWIND sample AS u
MATCH (u)-[s:SIMILAR]-(v) WHERE v IN sample AND u.userId < v.userId
WITH vm, u, s, v ORDER BY s.weight DESC
WITH vm, u, collect({s: s, v: v})[0..3] AS strongest
UNWIND strongest AS st
RETURN vm[toString(u.userId)] AS a,
       apoc.create.vRelationship(vm[toString(u.userId)], 'SIMILAR', {weight: st.s.weight}, vm[toString(st.v.userId)]) AS r,
       vm[toString(st.v.userId)] AS b;

// Крок 5: видаляємо проєкцію та тимчасові ребра (+ записану властивість community)
CALL gds.graph.drop('userSimilarity');
MATCH ()-[sim:SIMILAR]-() DELETE sim;
MATCH (u:User) WHERE u.community IS NOT NULL REMOVE u.community RETURN count(u) AS cleaned;

// ---------------------------------------------------------------------
// 5.3. Найкоротший шлях між користувачами (Dijkstra)
// ---------------------------------------------------------------------

// Проєкція потрібна та сама, що і для Louvain — пересотворіть, якщо видалили
// (той самий поріг = 5, що й у 5.2)
MATCH (u1:User)-[r1:RATED]->(m:Movie)<-[r2:RATED]-(u2:User)
WHERE r1.rating = 5 AND r2.rating = 5 AND id(u1) < id(u2)
WITH u1, u2, count(m) AS weight
WITH u1, u2, weight
ORDER BY weight DESC
LIMIT 50000
MERGE (u1)-[sim:SIMILAR]-(u2)
SET sim.weight = weight;

CALL gds.graph.project(
  'userGraph',
  'User',
  { SIMILAR: { orientation: 'UNDIRECTED', properties: 'weight' } }
)
YIELD graphName, nodeCount, relationshipCount;

// Крок 3a. Компоненти зв'язності (WCC) серед користувачів, що мають ребра SIMILAR
CALL gds.wcc.stream('userGraph')
YIELD nodeId, componentId
WITH componentId, count(*) AS size
WHERE size > 1
RETURN count(componentId) AS components, max(size) AS largestComponent, sum(size) AS usersInComponents;

// Крок 3a (2). Хаби графа схожості: користувачі з найбільшою кількістю ребер SIMILAR
MATCH (u:User)
WITH u, COUNT { (u)-[:SIMILAR]-() } AS simDegree
WHERE simDegree > 0
RETURN u.userId AS userId, simDegree,
       COUNT { (u)-[r:RATED]->() WHERE r.rating = 5 } AS fiveStars
ORDER BY simDegree DESC
LIMIT 5;

// Крок 3b. Dijkstra для кількох пар користувачів. Без relationshipWeightProperty
// кожне ребро коштує 1, тож totalCost = кількість кроків (рукостискань).
// Вагу weight як вартість не беру: Dijkstra мінімізує суму, і тоді шлях ішов би
// через найслабші зв'язки (найменше спільних фільмів) — це протилежне схожості.
UNWIND [[4169, 1680], [889, 4448], [1941, 2063], [4277, 1150], [27, 2894], [2837, 5535]] AS pair
MATCH (source:User {userId: pair[0]}), (target:User {userId: pair[1]})
CALL gds.shortestPath.dijkstra.stream('userGraph', {sourceNode: source, targetNode: target})
YIELD totalCost, nodeIds
RETURN source.userId AS fromUser, target.userId AS toUser, toInteger(totalCost) AS hops,
       size(nodeIds) - 2 AS intermediateUsers,
       [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path;

// Крок 3b (2). Візуалізація найдовшого шляху (screenshots/part5_dijkstra_path.png)
// найдовший найкоротший шлях у графі схожості (2837 -> 5535, 5 кроків)
MATCH (source:User {userId: 2837}), (target:User {userId: 5535})
CALL gds.shortestPath.dijkstra.stream('userGraph', {sourceNode: source, targetNode: target})
YIELD path
RETURN path;

// Крок 3c. Середня довжина шляху: від кожного користувача з ребрами SIMILAR
// рахую найкоротші шляхи до всіх досяжних (Delta-Stepping, вага = 1) і усереднюю.
MATCH (s:User) WHERE COUNT { (s)-[:SIMILAR]-() } > 0
CALL gds.allShortestPaths.delta.stream('userGraph', {sourceNode: s})
YIELD targetNode, totalCost
WITH s, targetNode, totalCost WHERE targetNode <> id(s)
RETURN count(*) AS reachablePairs,
       round(avg(totalCost), 3) AS avgPathLength,
       percentileDisc(totalCost, 0.5) AS medianPathLength,
       percentileDisc(totalCost, 0.9) AS p90PathLength,
       max(totalCost) AS diameter;

// Крок 3d. Розподіл довжин шляхів
MATCH (s:User) WHERE COUNT { (s)-[:SIMILAR]-() } > 0
CALL gds.allShortestPaths.delta.stream('userGraph', {sourceNode: s})
YIELD targetNode, totalCost
WITH targetNode, totalCost WHERE totalCost > 0
RETURN toInteger(totalCost) AS hops, count(*) AS pairs
ORDER BY hops;

CALL gds.graph.drop('userGraph');

// Прибираю тимчасові ребра SIMILAR, щоб граф повернувся до схеми частини 2
MATCH ()-[sim:SIMILAR]-() DELETE sim;
