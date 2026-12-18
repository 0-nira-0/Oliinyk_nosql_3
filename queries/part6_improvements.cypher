// =====================================================================
// Частина 6 (п. 3). Покращення схеми: окремий тип ребра LIKED для оцінок 4-5.
// Порівнюю PROFILE запитів 3 і 5 до і після, потім прибираю LIKED.
// (Покращення 1 — денормалізовані агрегати — виміряне в part4_supernodes.cypher, кроки 6c-6e.)
// =====================================================================

// Крок 1. Запит 3 у поточній схемі (RATED + фільтр за властивістю rating)
PROFILE
MATCH (a:User {userId: 1})-[ra:RATED]->(m:Movie)<-[rb:RATED]-(b:User {userId: 2})
WHERE ra.rating >= 4 AND rb.rating >= 4
RETURN count(m) AS commonHighMovies;

// Крок 2. Запит 5 у поточній схемі
PROFILE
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
WITH rec, sum(sim) AS score, count(other) AS supporters
RETURN rec.title AS movie, round(score, 3) AS score, supporters
ORDER BY score DESC, supporters DESC, movie
LIMIT 10;

// Крок 3. Додаю ребро LIKED поруч із RATED для кожної оцінки 4-5 (батчами)
CALL apoc.periodic.iterate(
  "MATCH (u:User)-[r:RATED]->(m:Movie) WHERE r.rating >= 4 RETURN u, m",
  "MERGE (u)-[:LIKED]->(m)",
  {batchSize: 10000, parallel: false}
)
YIELD batches, total, failedOperations
RETURN batches, total, failedOperations;

// Крок 4. Запит 3 через LIKED: фільтр став частиною обходу, властивості не читаються
PROFILE
MATCH (a:User {userId: 1})-[:LIKED]->(m:Movie)<-[:LIKED]-(b:User {userId: 2})
RETURN count(m) AS commonHighMovies;

// Крок 5. Запит 5 через LIKED: результат має збігтися з кроком 2
PROFILE
WITH 1 AS targetId, 5 AS minShared, 30 AS k
MATCH (target:User {userId: targetId})-[:LIKED]->(m:Movie)<-[:LIKED]-(other:User)
WITH target, other, minShared, k, count(m) AS shared
WHERE shared >= minShared
WITH target, other, k, shared,
     COUNT { (target)-[:LIKED]->() } AS targetLikes,
     COUNT { (other)-[:LIKED]->() } AS otherLikes
WITH target, other, k, toFloat(shared) / (targetLikes + otherLikes - shared) AS jaccard
ORDER BY jaccard DESC, other.userId
WITH target, k, collect({user: other, sim: jaccard})[0..k] AS neighbours
UNWIND neighbours AS nb
WITH target, nb.user AS other, nb.sim AS sim
MATCH (other)-[:LIKED]->(rec:Movie)
WHERE NOT (target)-[:RATED]->(rec)
WITH rec, sum(sim) AS score, count(other) AS supporters
RETURN rec.title AS movie, round(score, 3) AS score, supporters
ORDER BY score DESC, supporters DESC, movie
LIMIT 10;

// Крок 6. Прибираю LIKED, щоб граф знову відповідав схемі частини 1
CALL apoc.periodic.iterate(
  "MATCH ()-[l:LIKED]->() RETURN l",
  "DELETE l",
  {batchSize: 10000, parallel: false}
)
YIELD batches, total
RETURN batches, total;

MATCH ()-[l:LIKED]->() RETURN count(l) AS likedLeft;
