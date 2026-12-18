# Граф знань для рекомендаційної системи (Neo4j + MovieLens 1M)

Домашнє завдання 3 з дисципліни «NoSQL та векторні бази даних».
Автор: Mykyta Oliinyk.

Neo4j 5.18.1 Community + APOC 5.18.0 + GDS 2.6.9 у Docker (варіант A), датасет MovieLens 1M:
6 040 користувачів, 3 883 фільми, 1 000 209 оцінок, 18 жанрів.

## Зміст

- [Структура репозиторію](#структура-репозиторію)
- [Запуск з нуля](#запуск-з-нуля)
- [Частина 1. Схема графа](#частина-1-схема-графа)
- [Частина 2. Завантаження даних](#частина-2-завантаження-даних)
- [Частина 3. Запити](#частина-3-запити)
- [Частина 4. Супервузли](#частина-4-супервузли)
- [Частина 5. GDS: PageRank, Louvain, Dijkstra](#частина-5-gds-pagerank-louvain-dijkstra)
- [Частина 6. Аналіз і висновки](#частина-6-аналіз-і-висновки)
- [Відхилення від умови](#відхилення-від-умови)

## Структура репозиторію

```
.
├── docker-compose.yml            # Neo4j 5.18 + APOC + GDS
├── convert.py                    # .dat (Latin-1, '::') -> import/*.csv (UTF-8, ',')
├── import/                       # сюди convert.py пише CSV; самі CSV не комітяться
├── queries/
│   ├── part2_load.cypher         # обмеження, індекси, завантаження, перевірки
│   ├── part3.cypher              # запити частини 3
│   ├── part4_supernodes.cypher   # ступені вузлів, PROFILE, денормалізація
│   ├── part5_gds.cypher          # PageRank, Louvain, Dijkstra
│   └── part6_improvements.cypher # вимір покращення схеми (ребро LIKED)
├── run_cypher.py                 # виконує .cypher-файл і зберігає результати в outputs/
├── verify_pandas.py              # незалежна перевірка результатів через pandas/numpy
├── part6_sql.py                  # SQL-еквівалент запиту 5, перевірка в SQLite
├── requirements.txt
├── outputs/                      # збережені результати всіх запусків
└── screenshots/                  # скриншоти Neo4j Browser
```

CSV-файли і сирі `.dat` не входять у репозиторій: ліцензія GroupLens забороняє поширювати датасет
(«The user may not redistribute the data without separate permission»), а `ratings.csv` важить 22.6 МБ.
Їх відтворює `convert.py` (див. нижче).

## Запуск з нуля

Потрібні Docker (з `docker compose` v2), Python 3.12 і [uv](https://docs.astral.sh/uv/) (або звичайний `venv` + `pip`).

```bash
# 1. Датасет: завантажити, розпакувати .dat у корінь проєкту, конвертувати в CSV
curl -LO https://files.grouplens.org/datasets/movielens/ml-1m.zip
unzip -j ml-1m.zip 'ml-1m/*.dat' -d .
uv venv --python 3.12 .venv && uv pip install -r requirements.txt
.venv/bin/python convert.py            # пише import/movies.csv, ratings.csv, users.csv

# 2. Neo4j (перший старт ~1 хв: контейнер завантажує плагіни APOC і GDS)
docker compose up -d
# Neo4j Browser: http://localhost:7474, логін neo4j, пароль password123

# 3. Завантаження та всі запити (кожен файл можна також вставити в Neo4j Browser)
.venv/bin/python run_cypher.py queries/part2_load.cypher       outputs/part2_load_run1.txt
.venv/bin/python run_cypher.py queries/part2_load.cypher       outputs/part2_load_run2.txt  # перевірка ідемпотентності
.venv/bin/python run_cypher.py queries/part3.cypher            outputs/part3.txt
.venv/bin/python run_cypher.py queries/part4_supernodes.cypher outputs/part4_supernodes.txt
.venv/bin/python run_cypher.py queries/part5_gds.cypher        outputs/part5_gds.txt
.venv/bin/python run_cypher.py queries/part6_improvements.cypher outputs/part6_improvements.txt
.venv/bin/python verify_pandas.py > outputs/verification_pandas.txt
.venv/bin/python part6_sql.py > outputs/part6_sql.txt

# 4. Зупинка (-v видаляє і дані бази)
docker compose down
```

`run_cypher.py` ділить файл на окремі запити за `;` у кінці рядка, виконує їх по черзі через Bolt
і пише в `outputs/` текст кожного запиту, таблицю результату (до 60 рядків), лічильники змін, час,
а для запитів з `PROFILE` — сумарні db hits і дерево операторів плану.

Порядок важливий: частини 4-6 тимчасово додають у граф властивості й ребра і самі їх прибирають
наприкінці, тож після кожного файлу граф знову має схему з частини 1.
Увесь ланцюжок я двічі прогнав з порожньої бази (`docker compose down -v`); результати двох прогонів
збігаються, відрізняються лише час виконання і службові поля `jobId`/`creationTime` у виводі
`gds.graph.drop`. У `outputs/` — результати останнього прогону.

## Частина 1. Схема графа

![Схема з Neo4j Browser (CALL db.schema.visualization())](screenshots/part1_schema.png)

```
                    RATED {rating: INTEGER 1..5,
                           timestamp: INTEGER (Unix, с)}
   ┌────────────────────┐                      ┌─────────────────────────┐
   │ :User              │ ───────────────────▶ │ :Movie                  │
   │ userId     INTEGER │      1 000 209       │ movieId  INTEGER        │
   │ gender     STRING  │                      │ title    STRING         │
   │ age        INTEGER │                      │ year     INTEGER        │
   │ occupation INTEGER │                      └────────────┬────────────┘
   └────────────────────┘                                   │ HAS_GENRE (без властивостей)
         6 040 вузлів                     3 883 вузли       │ 6 408 ребер
                                                            ▼
                                               ┌─────────────────────────┐
                                               │ :Genre                  │
                                               │ name     STRING         │
                                               └─────────────────────────┘
                                                        18 вузлів

Обмеження унікальності: User.userId, Movie.movieId, Genre.name (кожне = range-індекс)
Додатковий range-індекс: Movie.year
```

**Властивості та типи.**

- `userId`, `movieId` — `INTEGER`, а не рядки з CSV: ключі порівнюються як числа, індекс компактніший,
  і `MATCH (:User {userId: 1})` не зламається через `'1'` vs `1`.
- `User.age` і `User.occupation` — `INTEGER`, але це **коди**, а не значення: `age` = нижня межа вікової
  групи (1 = «до 18», 18 = «18-24», …, 56 = «56+»), `occupation` = код професії 0..20 з README датасету.
  Рахувати по них середнє безглуздо, тому в запитах я беру медіану або групую.
  Поштовий індекс `convert.py` з умови відкидає, і для запитів він не потрібен.
- `Movie.title` лишаю повним, як у датасеті (`Toy Story (1995)`): так однакові назви різних років
  (`Hamlet (1990)` і `Hamlet (1996)`) відрізняються у виводі. `year` окремо вирізаю з кінця назви в
  `INTEGER`: у всіх 3 883 назвах рік стоїть в кінці у дужках (перевірено: `moviesWithYear = 3883`,
  діапазон 1919-2000), і по числу можна фільтрувати діапазоном через індекс.
- `RATED.rating` — `INTEGER`: у MovieLens 1M лише цілі зірки 1-5, `avg()` все одно повертає `FLOAT`.
- `RATED.timestamp` — `INTEGER` (секунди Unix), як у джерелі. `datetime` на мільйоні ребер займав би
  більше місця, а для діапазонних фільтрів вистачає числа; людський вигляд дає
  `datetime({epochSeconds: r.timestamp})` під час читання (перевірка в частині 2: оцінки з
  2000-04-25 по 2003-02-28).
- Жанри не зберігаю списком на `Movie` — тільки вузлами `Genre` (див. питання 3).

### 1. Які сутності стали вузлами, а які — ребрами? Чому?

Вузли — це іменники, до яких я звертаюся напряму і від яких починаю обхід: користувач, фільм, жанр.
У кожного є власний ідентифікатор і власні атрибути, і кожен бере участь у кількох зв'язках.
Ребра — дієслова між ними: користувач *оцінив* фільм (`RATED`), фільм *має* жанр (`HAS_GENRE`).
`RATED` несе дві властивості (оцінка і час), але сама по собі оцінка не має сенсу без пари
«хто + що», тому це ребро з властивостями — так само як `INCLUDES {qty, unit_price}` у прикладі з
інтернет-магазином з лекції, де проміжний вузол `OrderItem` прибрали.
Демографію (`gender`, `age`, `occupation`) я лишив властивостями `User`, а не вузлами `:AgeGroup`
чи `:Occupation`: жоден запит з умови не ходить «через» вікову групу, а 7 вузлів віку на 6 040
користувачів були б новими супервузлами без користі.

### 2. Оцінка — це ребро `RATED` чи окремий вузол `Rating`?

Я обрав ребро `(User)-[:RATED {rating, timestamp}]->(Movie)`.

За ребро:
- запити рекомендацій — це обходи `User → Movie ← User → Movie`. З ребром це 3 хопи, з вузлом
  `Rating` — 6 хопів і вдвічі більше вузлів у пам'яті під час обходу;
- 1 000 209 вузлів `Rating` плюс 2 000 418 ребер замість 1 000 209 ребер: база й час завантаження
  помітно ростуть, а `apoc.periodic.iterate` мав би створювати три об'єкти на рядок замість одного;
- у оцінки немає власних зв'язків: її ніхто не коментує, вона не входить у сесію чи список.
  За правилом з лекції «проміжний вузол виправданий, лише якщо у нього є власні атрибути і зв'язки»
  вузол тут зайвий.

Що я втрачаю:
- на ребро не можна повісити інше ребро. Якщо з'являться історія переоцінок, відгук з лайками
  інших користувачів або оцінка в рамках «сесії» перегляду, `Rating` доведеться зробити вузлом;
- у моїй схемі між парою (User, Movie) може бути лише одне ребро `RATED` (це гарантує `MERGE`).
  Повторна оцінка того самого фільму перезапише стару, і історія зміни думки зникне. У MovieLens 1M
  дублікатів пар немає (`duplicatedPairs = 0`), тож для цих даних це не проблема;
- індексувати можна і властивості ребер (relationship range index), але пошук «усі оцінки за
  тиждень» по вузлах `Rating` з індексом на `timestamp` природніший, ніж скан ребер.

Для рекомендаційного рушія, де основні запити — обходи, ребро вигідніше; вузол `Rating` я б узяв,
якби оцінка стала окремою сутністю з власними зв'язками.

### 3. Чому жанри — окремі вузли `Genre`, а не список у властивості `Movie`?

- Жанр — це точка входу для обходу. `MATCH (:Genre {name: 'Thriller'})<-[:HAS_GENRE]-(m)` знаходить
  жанр через індекс обмеження унікальності й іде лише по 492 ребрах. Зі списком
  `m.genres = ['Thriller', …]` Neo4j мусить переглянути всі 3 883 фільми і для кожного розібрати
  список: звичайний індекс по елементах списку не працює для `'Thriller' IN m.genres`.
- Через спільний вузол жанру фільми стають сусідами у 2 хопи: «фільми того самого жанру»,
  «жанровий профіль користувача» (`User → Movie → Genre`), жанрова схожість користувачів — це прості
  патерни, а зі списками — ручні перетини масивів.
- Немає розбіжностей у написанні: жанр існує в одному екземплярі (`Genre.name` унікальний), тому
  `Children's` з апострофом записаний один раз, а не 251 раз у різних списках.
- На вузол жанру можна покласти власні дані (кількість фільмів, середня оцінка, опис) — я так і
  роблю в частині 4 (денормалізація агрегатів).
- Ціна — жанри стають відносними супервузлами (Drama пов'язана з 41.3% усіх фільмів), це я
  розбираю в частині 4.

## Частина 2. Завантаження даних

### Підготовка файлів (`convert.py`)

`convert.py` з умови я виконав без змін логіки (виправив лише `\\` → `\`, див.
[відхилення](#відхилення-від-умови)). Перевірив пастки датасету:

| Пастка | Що в даних | Як оброблено |
|---|---|---|
| Кодування Latin-1 | 50 назв з не-ASCII символами (`Misérables, Les (1995)`, `Kådisbellan`) | `open(..., encoding='latin-1')` → запис у UTF-8; у базі назви коректні (перевірка 9 у `outputs/part2_load_run1.txt`) |
| Коми в назвах | 993 назви (`Usual Suspects, The (1995)`) | `csv.writer` бере такі поля в лапки, `LOAD CSV` їх правильно розбирає |
| Лапки / `\` у назвах | немає жодної | — |
| Рік у назві | у всіх 3 883 назвах в кінці `(YYYY)` | `substring` останніх 6 символів → `INTEGER` |
| Жанри через `\|` | 1-6 жанрів на фільм, 18 різних | `split(row.genres, '\|')` + `UNWIND` |
| `Children's` з апострофом | 251 фільм | значення йде з CSV як параметр рядка, в Cypher-літерали не потрапляє; якщо писати руками — `"Children's"` у подвійних лапках |
| Фільми без оцінок | 177 з 3 883 | вузли створюються все одно (очікується 3 883), але в агрегатах їх немає |
| Дублікати (user, movie) | 0 | `MERGE` все одно захищає від них при повторі |

### Запити `queries/part2_load.cypher`

**0. Обмеження і індекси — до вузлів, а не лише до ребер.**

```cypher
CREATE CONSTRAINT user_id_unique IF NOT EXISTS
FOR (u:User) REQUIRE u.userId IS UNIQUE;
CREATE CONSTRAINT movie_id_unique IF NOT EXISTS
FOR (m:Movie) REQUIRE m.movieId IS UNIQUE;
CREATE CONSTRAINT genre_name_unique IF NOT EXISTS
FOR (g:Genre) REQUIRE g.name IS UNIQUE;
CREATE INDEX movie_year_idx IF NOT EXISTS
FOR (m:Movie) ON (m.year);
CALL db.awaitIndexes(300);
```

Умова вимагає індекси до ребер; я створюю їх ще раніше, до вузлів. Обмеження унікальності в Neo4j 5
автоматично створює range-індекс, тому кожен `MERGE (u:User {userId: …})` шукає вузол через
`NodeUniqueIndexSeek`, а не перебирає всі вузли лейбла (без індексу 6 040 `MERGE` дали б
~18 млн порівнянь). Друга причина — саме обмеження: навіть якщо скрипт запустити двічі паралельно,
база не дасть створити два вузли з однаковим ключем. `IF NOT EXISTS` робить ці команди
ідемпотентними. Індекс на `Movie.year` — для фільтрів за роком (запити типу «фільми 90-х»).
`db.awaitIndexes` чекає, поки індекси стануть `ONLINE`, інакше перші `MERGE` ще не використали б їх.

**1. Користувачі.**

```cypher
LOAD CSV WITH HEADERS FROM 'file:///users.csv' AS row
MERGE (u:User {userId: toInteger(row.userId)})
SET u.gender     = row.gender,
    u.age        = toInteger(row.age),
    u.occupation = toInteger(row.occupation);
```

`MERGE` лише по ключу, решта полів — через `SET`. Якби я написав
`MERGE (u:User {userId: …, gender: …, age: …})`, то при зміні будь-якого атрибута у файлі `MERGE`
не знайшов би вузол і створив би дубль з тим самим `userId` (а з обмеженням — упав би з помилкою).
`LOAD CSV` читає все як рядки, тому числові поля перетворюю `toInteger`. 6 040 рядків — одна
транзакція, батчі тут не потрібні.

**2. Фільми.**

```cypher
LOAD CSV WITH HEADERS FROM 'file:///movies.csv' AS row
WITH row, trim(row.title) AS title
MERGE (m:Movie {movieId: toInteger(row.movieId)})
SET m.title = title,
    m.year  = toInteger(substring(title, size(title) - 5, 4));
```

Рік беру з останніх символів назви `"... (1995)"`: `size(title) - 5` — позиція першої цифри.
`trim` прибирає можливі пробіли в кінці, щоб зсув не з'їхав.

**3. Жанри та `HAS_GENRE`.**

```cypher
LOAD CSV WITH HEADERS FROM 'file:///movies.csv' AS row
MATCH (m:Movie {movieId: toInteger(row.movieId)})
UNWIND split(row.genres, '|') AS genreName
MERGE (g:Genre {name: genreName})
MERGE (m)-[:HAS_GENRE]->(g);
```

`split` перетворює `"Animation|Children's|Comedy"` на список, `UNWIND` — на 3 рядки. Перший `MERGE`
створює жанр один раз і далі знаходить його через індекс, другий не дублює ребро при повторі.
`MATCH` (а не `MERGE`) для фільму — бо фільми вже створені кроком 2; якщо фільму немає, рядок просто
пропускається, а не створює порожній вузол.

**4. Оцінки — батчами.**

```cypher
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
```

Перший запит лише стрімить рядки CSV, другий виконується для кожного рядка, і кожні 10 000 рядків
комітяться окремою транзакцією. Так 1 000 209 ребер ідуть 101 транзакцією (`batches = 101`,
`failedOperations = 0`), і жодна транзакція не тримає в пам'яті мільйон змін.
`batchSize: 10000` замість 1 000 з прикладу лекції: одна зміна ребра з двома властивостями займає
сотні байтів, 10 000 таких змін — кілька МБ, що для heap 2 ГБ безпечно, а комітів у 10 разів менше.
Вузли шукаю через `MATCH` по індексованих ключах. Ребро — через `MERGE`, щоб повторний запуск не
створив другу оцінку тієї самої пари; `SET` після `MERGE` оновлює значення, якщо вони змінилися.
У фінальному прогоні з порожньої бази весь крок зайняв 17.5 с.

**Чому `parallel: false`.** `MERGE` ребра блокує обидва його кінці. Популярні фільми (American
Beauty — 3 428 оцінок) трапляються майже в кожному батчі, тож паралельні батчі постійно чекали б
один на одного на тих самих вузлах і могли б ловити deadlock-и; батч з помилкою відкочується
цілком, і його ребра просто не з'являються — видно це лише в `failedOperations`/`errorMessages`. До того ж рядки в `ratings.csv` відсортовані за користувачем,
тож сусідні батчі б'ються за один і той самий вузол `User`. `parallel: true` має сенс, лише якщо тіло
не бере блокувань на спільних вузлах — наприклад, `CREATE` ребер у порожню базу, де дублікатів
гарантовано немає. Мені ж важливіша ідемпотентність, ніж кілька секунд.

**5-10. Перевірки** (результати — `outputs/part2_load_run1.txt`):

![Кількості після завантаження](screenshots/part2_counts.png)

| Перевірка | Очікується | Отримано |
|---|---|---|
| `count(:User)` | 6 040 | 6 040 |
| `count(:Movie)` | 3 883 | 3 883 |
| `count(:RATED)` | 1 000 209 | 1 000 209 |
| `count(:Genre)` | 18 | 18 |
| `count(:HAS_GENRE)` | 6 408 (сума жанрів по всіх фільмах, pandas) | 6 408 |
| пари (User, Movie) з > 1 ребром `RATED` | 0 | 0 |
| фільми з `year` | 3 883, 1919-2000 | 3 883, 1919-2000 |
| розподіл оцінок 1/2/3/4/5 | 56 174 / 107 557 / 261 197 / 348 971 / 226 310 | збігається |
| типи `rating`, `timestamp` | `INTEGER` | `INTEGER NOT NULL` |
| `Misérables, Les (1995)`, `Kådisbellan` | без «кракозябр» | коректно |
| індекси | 4 `RANGE`, `ONLINE` | 4 `RANGE`, `ONLINE` |

Ті самі кількості незалежно рахує `verify_pandas.py` прямо з CSV (`outputs/verification_pandas.txt`).

**Ідемпотентність.** Я запустив `part2_load.cypher` вдруге на заповненій базі
(`outputs/part2_load_run2.txt`). Друга спроба не створила жодного вузла, ребра, індексу чи
обмеження: лічильники `nodes_created`, `relationships_created`, `constraints_added` зникли, лишилися
тільки `properties_set` (перезапис тих самих значень через `SET`). Усі перевірки після другого
запуску дали ті самі 6 040 / 3 883 / 1 000 209 / 18 / 6 408 і 0 дублікатів. Порівняння двох файлів
без рядків з часом:

```
< зміни: constraints_added=1                      (x3)
< зміни: indexes_added=1
< зміни: labels_added=6040, nodes_created=6040, properties_set=24160
> зміни: properties_set=18120
< зміни: labels_added=3883, nodes_created=3883, properties_set=11649
> зміни: properties_set=7766
< зміни: labels_added=18, nodes_created=18, properties_set=18, relationships_created=6408
```

## Частина 3. Запити

Усі запити — `queries/part3.cypher`, повний вивід — `outputs/part3.txt`, скриншоти з Neo4j Browser
(перші рядки результату) — `screenshots/part3_*.png`. Параметри (жанр, поріг, userId) винесені в
перший `WITH`, щоб запит однаково працював у Browser і в `cypher-shell` без `:param`.
Кожен результат я перевірив незалежно через pandas/numpy (`verify_pandas.py`,
`outputs/verification_pandas.txt`) — усі числа збіглися.

### Запит 1. Фільми жанру Thriller із середнім рейтингом > 4.0

```cypher
// 1a — буквально за умовою
WITH 'Thriller' AS genreName, 4.0 AS minAvg
MATCH (:Genre {name: genreName})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-(:User)
WITH m, minAvg, toFloat(sum(r.rating)) / count(r) AS avgRating, count(r) AS numRatings
WHERE avgRating > minAvg
RETURN m.title AS movie, round(avgRating, 3) AS avgRating, numRatings
ORDER BY avgRating DESC, numRatings DESC;

// 1b — з мінімумом 100 оцінок
WITH 'Thriller' AS genreName, 4.0 AS minAvg, 100 AS minRatings
MATCH (:Genre {name: genreName})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-(:User)
WITH m, minAvg, minRatings, toFloat(sum(r.rating)) / count(r) AS avgRating, count(r) AS numRatings
WHERE avgRating > minAvg AND numRatings >= minRatings
RETURN m.title AS movie, m.year AS year, round(avgRating, 3) AS avgRating, numRatings
ORDER BY avgRating DESC, numRatings DESC;
```

Як працює: жанр знаходиться через індекс `genre_name_unique`, далі обхід іде лише по 492 фільмах
жанру і їхніх 189 680 оцінках, а не по всьому мільйону. `WITH m, …` групує оцінки по фільму,
фільтр на середнє стоїть після агрегації (аналог `HAVING`). Строго `> 4.0`, як в умові.

Дві пастки, які я перевірив:

1. **Мала вибірка.** Фільм з однією оцінкою 5 формально має середнє 5.0. По всьому датасету
   370 фільмів мають середнє > 4.0, і 27 з них — менше ніж 10 оцінок (мінімум — 1 оцінка),
   ще 44 — від 10 до 99 (запит 1c). Тому основна відповідь — 1b з порогом **100 оцінок**. Чому 100:
   стандартне відхилення оцінок у датасеті ≈ 1.12, тож похибка середнього при n = 100 — близько
   1.12 / √100 ≈ 0.11, і «вище 4.0» вже означає щось стабільне. 100 — також приблизно медіана
   кількості оцінок на фільм (123.5 серед фільмів з оцінками).
   У Thriller ця пастка майже не спрацювала: буквальна версія дає **52** фільми, з порогом — **51**;
   випав лише `Spiral Staircase, The (1946)` (43 оцінки, середнє 4.047).
2. **Похибка `avg()`.** Для `Innocents, The (1961)` (Thriller, 23 оцінки, сума 92) вбудований
   `avg()` повертає 3.999999999999999, хоча 92/23 = 4.0 рівно (запит 1d). Для `> 4.0` фільм виключається
   правильно в обох випадках, але при `>= 4.0` `avg()` загубив би його. Тому рахую середнє як
   `toFloat(sum) / count` — для цілих оцінок це дає точне значення.

Цікава деталь даних: на першому місці `Close Shave, A (1995)` (Wallace & Gromit) — у MovieLens він
справді позначений як `Animation|Comedy|Thriller`. Це особливість розмітки жанрів, а не помилка запиту.

![Запит 1a](screenshots/part3_q1a_thriller_literal.png)
![Запит 1b](screenshots/part3_q1b_thriller_min100.png)
![Запит 1c](screenshots/part3_q1c_small_samples.png)

### Запит 2. Користувачі, які поставили 5 більш ніж 50 фільмам

```cypher
MATCH (u:User)-[r:RATED]->(:Movie)
WHERE r.rating = 5
WITH u, count(r) AS fiveStars
WHERE fiveStars > 50
RETURN u.userId AS userId, u.gender AS gender, u.age AS ageGroup,
       fiveStars, COUNT { (u)-[:RATED]->() } AS totalRatings
ORDER BY fiveStars DESC, userId;
```

Фільтр `r.rating = 5` стоїть до агрегації, тож рахуються лише п'ятірки; `> 50` — після, по
результату `count`. `COUNT { (u)-[:RATED]->() }` додає контекст: скільки всього оцінок у
користувача (ступінь вузла читається без обходу). Запит 2b рахує підсумок і межу.

Результат: **1 390** користувачів. Ще **39** мають рівно 50 п'ятірок — вони не потрапляють, бо в
умові «більш ніж 50». Лідер — userId 4277: 571 п'ятірка з 1 743 оцінок.

![Запит 2a](screenshots/part3_q2a_five_star_users.png)
![Запит 2b](screenshots/part3_q2b_five_star_summary.png)

### Запит 3. Фільми, які обидва користувачі (1 і 2) оцінили на ≥ 4

```cypher
WITH 1 AS userA, 2 AS userB, 4 AS minRating
MATCH (a:User {userId: userA})-[ra:RATED]->(m:Movie)<-[rb:RATED]-(b:User {userId: userB})
WHERE ra.rating >= minRating AND rb.rating >= minRating
RETURN m.title AS movie, ra.rating AS ratingUser1, rb.rating AS ratingUser2
ORDER BY ratingUser1 + ratingUser2 DESC, movie;
```

Один патерн з двома якорями: обидва користувачі знаходяться через індекс, а планувальник
з'єднує їхні списки оцінок (53 і 129 оцінок) замість обходу всього графа. Обидві умови `>= 4`
перевіряються на ребрах. Спільних фільмів у них 7, з них 6 обидва оцінили на 4-5
(`One Flew Over the Cuckoo's Nest`, `Awakenings`, `Dead Poets Society`, `Driving Miss Daisy`,
`Saving Private Ryan`, `To Kill a Mockingbird`); `Pleasantville` обидва поставили 3, тому його немає.

![Запит 3](screenshots/part3_q3_common_high.png)

### Запит 4. Жанри зі стабільно високими оцінками

```cypher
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
```

«Стабільно високі» я розумію як високе середнє **і** малий розкид, тому крім середнього й кількості
оцінок рахую стандартне відхилення (через суму квадратів: σ² = E[x²] − E[x]²) і частку оцінок 4-5.
Спершу агрегую оцінки по фільму (3 706 рядків), а вже потім розкладаю по жанрах: так кожне з
1 000 209 ребер `RATED` читається один раз. Наївний варіант
`(g:Genre)<-[:HAS_GENRE]-(m)<-[r:RATED]-()` читав би оцінку багатожанрового фільму окремо для
кожного його жанру. Оцінка фільму з кількома жанрами зараховується кожному з них — інакше не можна,
бо жанр у MovieLens не має «основного».

| genre | avgRating | numRatings | stdDev | pctHigh | movies |
|---|---|---|---|---|---|
| Film-Noir | 4.075 | 18 261 | 0.933 | 76.3 | 44 |
| Documentary | 3.933 | 7 910 | 1.033 | 72.3 | 110 |
| War | 3.893 | 68 527 | 1.065 | 69.4 | 141 |
| Drama | 3.766 | 354 529 | 1.046 | 64.4 | 1 493 |
| … | | | | | |
| Children's | 3.422 | 72 186 | 1.161 | 51.6 | 250 |
| Horror | 3.215 | 76 386 | 1.226 | 44.6 | 339 |

Film-Noir — найстабільніший: найвище середнє (4.075), найменший розкид (0.933) і 76.3% оцінок 4-5.
Але це лише 44 фільми і 18 261 оцінка, і серед них багато визнаної класики — тобто ефект відбору:
нуар дивляться ті, хто його свідомо шукає. Серед масових жанрів найкращий Drama (3.766 на 354 529
оцінках). Horror — навпаки, найнижче середнє і найбільший розкид (1.226): глядачі розходяться.

![Запит 4](screenshots/part3_q4_genres.png)

### Запит 5. Рекомендації «користувачі зі схожими смаками також дивилися»

```cypher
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
```

Це класична user-based collaborative filtering у три кроки:

1. **Кандидати в сусіди**: усі, хто оцінив на 4-5 хоча б один фільм, який користувач 1 теж оцінив
   на 4-5 (`User → Movie ← User`). Беру лише тих, у кого ≥ 5 спільних «лайків», щоб випадковий
   один збіг не робив людину «схожою».
2. **Схожість — коефіцієнт Жаккара** `|A ∩ B| / |A ∪ B|` між множинами фільмів, оцінених на 4-5.
   Просто «кількість спільних фільмів» я відкинув: тоді найсхожішими завжди виходять користувачі
   з 1 000-2 000 оцінок, які збігаються з усіма (супервузли з частини 4). Жаккар ділить на розмір
   об'єднання і штрафує таких «всеїдних». Розміри множин читаю через `COUNT { … }`.
   Сортую за схожістю (при рівності — за userId, щоб результат був відтворюваним) і беру k = 30.
3. **Кандидати в рекомендації**: фільми, які сусіди оцінили на 4-5, **крім усіх фільмів, які
   користувач 1 уже оцінив** (будь-якою оцінкою — «ще не дивився» = немає ребра `RATED`).
   Бал = сума схожостей сусідів, яким фільм сподобався: голос ближчого сусіда важить більше.
   `supporters` — скільки з 30 сусідів його лайкнули.

Чи результат правдоподібний: користувач 1 — дівчина до 18 років (K-12 student); серед фільмів,
які вона оцінила на 4-5, Drama 21, Children's 18, Animation 14, Musical 12 (запит 5b). Рекомендації —
`Little Mermaid` (бал 3.191, 18 з 30 сусідів), `Lion King`, `Babe`, `Jungle Book`, `Lady and the Tramp`,
`Peter Pan` і загальні хіти (`Star Wars V/VI`, `Shawshank Redemption`). Тобто система вгадала
профіль «діснеївські мультфільми + мейнстрим» без жодної інформації про жанри в самому запиті.
pandas-реалізація того самого алгоритму дала ідентичний топ-10 з тими самими балами.

![Запит 5](screenshots/part3_q5_recommendations.png)
![Запит 5b](screenshots/part3_q5b_user1_profile.png)

### Запит 6. Найкоротший ланцюжок між двома користувачами через спільні фільми

```cypher
// 6b
MATCH (a:User {userId: 1}), (b:User {userId: 2204})
MATCH p = shortestPath((a)-[:RATED*..6]-(b))
RETURN length(p) AS pathLength,
       [n IN nodes(p) | CASE WHEN n:User THEN 'User ' + n.userId ELSE n.title END] AS chain,
       [r IN relationships(p) | r.rating] AS ratings;
```

`shortestPath` шукає шлях двонаправленим BFS. Напрямок не вказаний (`-[:RATED*..6]-`), бо ланцюжок
іде `User → Movie ← User → …`, тобто ребра проходяться і за напрямком, і проти. `*..6` обмежує
пошук шістьма ребрами: без верхньої межі BFS на графі з мільйоном ребер міг би розгорнутися дуже
широко, якщо шляху немає. Обидва кінці знаходяться через індекс.

Я взяв дві пари:

| Запит | Пара | Довжина | Ланцюжок |
|---|---|---|---|
| 6a | 1 і 2 | 2 | User 1 → Awakenings (1990) ← User 2 |
| 6b | 1 і 2204 | 4 | User 1 → Dead Poets Society ← User 6040 → Invasion of the Body Snatchers (1956) ← User 2204 |
| 6d (лише оцінки ≥ 4) | 1 і 2204 | 4 | User 1 → Dead Poets Society ← User 5996 → Fly, The (1958) ← User 2204 |

Користувач 2204 — чоловік 56+, який оцінив 33 фільми: 30 з них — 1950-х років, 29 мають жанр Sci-Fi
(класичні «фільми про монстрів і тарілки»; `outputs/verification_pandas.txt`). З дівчинкою-підлітком у нього немає жодного спільного фільму,
тому шлях не може бути коротшим за 4. Запит 6c показує, що найкоротших ланцюжків довжини 4 між ними
**102 422**, і вони проходять через **1 830** різних користувачів-посередників. `shortestPath`
повертає лише один з рівнозначних шляхів, тож конкретний фільм-посередник — випадковий вибір із
багатьох; стабільна тут саме довжина. Запит 6d додає умову
`all(r IN relationships(p) WHERE r.rating >= 4)`: ланцюжок «за смаком», де кожна ланка — оцінка 4-5;
він теж має довжину 4.

![Запит 6a](screenshots/part3_q6a_path_1_2.png)
![Запит 6b](screenshots/part3_q6b_path_1_2204.png)
![Запит 6c](screenshots/part3_q6c_all_shortest.png)
![Запит 6d](screenshots/part3_q6d_taste_path.png)
![Запит 6e — шлях у вигляді графа](screenshots/part3_q6e_path_graph.png)

**Що означає довжина шляху?** Граф двочастковий: ребра `RATED` з'єднують лише `User` і `Movie`.
Тому шлях між двома користувачами завжди має парну довжину, і кожні 2 ребра — це один «крок»
між людьми через фільм. Кількість проміжних користувачів = довжина / 2 − 1.

- **Довжина 2** (`User → Movie ← User`): обидва оцінили один і той самий фільм — прямий спільний
  досвід. Важливо: «оцінили», а не «сподобався» — без фільтра на `rating` оцінки можуть бути
  протилежними (у 6b перша ланка — 4 і 3).
- **Довжина 4** (`User → Movie ← User → Movie ← User`): спільного фільму немає, але є посередник,
  який має спільний фільм з кожним із двох. Це «друг друга» у термінах смаку: зв'язок слабший,
  тут уже можлива рекомендація через транзитивність.
- **Довжина 6**: потрібні двоє посередників — смаки дуже далекі.

**Наскільки тісний цей світ** (`verify_pandas.py`, точно для всіх 18 237 780 пар користувачів):
95.8% пар (17 472 510) мають хоча б один спільний фільм — довжина 2; решта 4.2% (765 270 пар) —
довжина 4; пар з довжиною 6 і більше **немає взагалі**. Тобто діаметр «користувацької» частини
графа — 4, і ліміт `*..6` ніколи не спрацьовує як обрізання. Причина — популярні фільми: American
Beauty оцінили 3 428 з 6 040 користувачів, і майже будь-які двоє зустрічаються на якомусь хіті.
Найізольованіший користувач — саме 2204: спільні фільми він має лише з 1 855 іншими.

## Частина 4. Супервузли

Запити — `queries/part4_supernodes.cypher`, вивід — `outputs/part4_supernodes.txt`.

**Крок 1 — пошук вузлів з аномально великою кількістю ребер** (той самий запит, що в лекції, але
`size((n)--())` у Neo4j 5 більше не підтримується, тож ступінь рахую через `COUNT { (n)--() }` —
Neo4j бере його прямо зі сховища, не перебираючи ребра):

```cypher
MATCH (n)
WITH n, COUNT { (n)--() } AS degree
WHERE degree > 1000
RETURN labels(n)[0] AS label,
       coalesce(n.title, n.name, 'User ' + toString(n.userId)) AS node,
       degree
ORDER BY degree DESC
LIMIT 20;
```

![Топ вузлів за ступенем](screenshots/part4_top_degree.png)

**Крок 2 — розподіл ступенів для кожного лейбла** (медіана, середнє, 99-й перцентиль, максимум):

| label | вузлів | min | медіана | середнє | p99 | max |
|---|---|---|---|---|---|---|
| Movie | 3 883 | 1 | 111 | 259.2 | 1 785 | 3 430 |
| User | 6 040 | 20 | 96 | 165.6 | 909 | 2 314 |
| Genre | 18 | 44 | 211 | 356 | 1 603 | 1 603 |

![Ступені за лейблами](screenshots/part4_degree_by_label.png)

Ступінь фільму = його оцінки + 1-6 ребер `HAS_GENRE` (American Beauty: 3 428 + 2 = 3 430).
Мінімум 1 у фільмів — це 177 фільмів без жодної оцінки. Мінімум 20 у користувачів відповідає README
датасету («each user has at least 20 ratings»).

**Крок 3 — топ-10 окремо** для користувачів, фільмів і всі 18 жанрів. Для жанрів рахую також,
скільки ребер `RATED` «стоїть за» жанром, бо саме їх обходить запит `Genre → Movie ← User`:

| genre | ребер HAS_GENRE | % усіх фільмів | оцінок за жанром |
|---|---|---|---|
| Drama | 1 603 | 41.3 | 354 529 |
| Comedy | 1 200 | 30.9 | 356 580 |
| Action | 503 | 13.0 | 257 457 |
| Thriller | 492 | 12.7 | 189 680 |
| … | | | |
| Film-Noir | 44 | 1.1 | 18 261 |

![Жанри](screenshots/part4_genres.png)

**Крок 4 — формальний критерій**: вузол, ступінь якого в 10+ разів більший за медіану свого лейбла.
Таких фільмів 165 (ступінь від 1 114 до 3 430), користувачів 48 (від 962 до 2 314). Жоден жанр під
цей критерій не підпадає: медіана жанру — 211, а Drama має 1 603 < 2 110.

**Кроки 5-6 — вплив на швидкість (PROFILE, db hits).**

| Запит (однаковий шаблон, той самий індекс) | db hits |
|---|---|
| 5a: п'ятірки від жінок для American Beauty (3 428 оцінок) | 8 920 |
| 5b: те саме для Spiral Staircase (43 оцінки) | 111 |
| 5c: середня оцінка жанру Drama через `Genre → Movie ← User` | 1 071 200 |
| 5d: те саме для Film-Noir | 55 002 |
| 6c: Drama через денормалізовані поля `g.ratingSum / g.ratingCount` | 4 |
| 6e: запит 1b (Thriller, ≥ 100 оцінок, avg > 4) по ребрах `RATED` | 571 486 |
| 6d: той самий запит 1b через поля `m.ratingCount`, `m.ratingSum` | 1 377 (той самий результат: 51 фільм) |

### 1. Які вузли виявилися супервузлами? Скільки у них зв'язків?

В абсолютних числах тут немає «мільйонних» супервузлів як у лекції, але відносно свого лейбла є три
групи:

- **Популярні фільми.** American Beauty — 3 430 ребер (3 428 оцінок, тобто його оцінили 57% усіх
  користувачів), три частини Star Wars — 2 888-2 995, Jurassic Park — 2 675. При медіані 111 це
  в 20-30 разів більше. 165 фільмів перевищують медіану в 10+ разів.
- **«Всеїдні» користувачі.** userId 4169 — 2 314 оцінок, 1680 — 1 850, 4277 — 1 743 при медіані 96.
  48 користувачів вище за 10 × медіану.
- **Жанри.** Їх лише 18, і за кількістю ребер (Drama — 1 603, Comedy — 1 200) вони навіть менші за
  топові фільми. Але Drama пов'язана з 41.3% усіх фільмів, Comedy — з 30.9%, і за кожним із них
  стоїть понад 350 тисяч оцінок. Тобто жанр — супервузол не за власним ступенем, а за тим, скільки
  графа він «відкриває» за наступний хоп.

### 2. Чому запит через такий вузол повільніший, ніж через звичайний, з тими самими індексами?

Індекс допомагає лише **знайти** стартовий вузол: в обох запитах 5a і 5b це
`NodeUniqueIndexSeek` з 2 db hits. Далі починається `Expand(All)` — Neo4j зберігає ребра вузла як
зв'язний список (для щільних вузлів — згрупований за типом і напрямком), і щоб перевірити умову
`r.rating = 5 AND u.gender = 'F'`, він мусить пройти **кожне** ребро, прочитати властивість ребра і
властивість сусіда. Індекс по `User.gender` тут не допоможе: фільтр стоїть на кінці обходу, а не
на старті. Тому вартість пропорційна ступеню: 3 431 db hits на `Expand` для American Beauty проти
45 для фільму з 43 оцінками, разом 8 920 проти 111 (у 80 разів). Через жанр ефект множиться:
Drama → 1 603 фільми → 354 529 оцінок дає 1 071 200 db hits, Film-Noir — 55 002. Index-free
adjacency (O(1) на крок) перестає бути перевагою, коли «один крок» — це тисячі ребер.
Додатково щільний вузол — точка конкуренції за блокування при записі: кожна нова оцінка American
Beauty блокує той самий вузол (це я бачив у частині 2, коли обирав `parallel: false`).

### 3. Яку стратегію з лекцій я б застосував?

Для цього датасету — **Стратегію 3 (денормалізація агрегатів)**, і саме для жанрів та популярних
фільмів, бо майже всі «важкі» запити тут агрегаційні: середня оцінка жанру, середня оцінка фільму,
кількість оцінок. Я перевірив її на практиці (кроки 6a-6e): записав у кожен `Movie`
`ratingCount` і `ratingSum` (через `apoc.periodic.iterate` батчами по 500 фільмів), а в кожен `Genre`
— `movieCount`, `ratingCount`, `ratingSum`. Зберігаю суму, а не готове середнє, бо суму й лічильник
можна оновлювати інкрементно при кожній новій оцінці (`SET m.ratingCount = m.ratingCount + 1,
m.ratingSum = m.ratingSum + $rating`), а середнє рахувати при читанні.
Результат: середня оцінка Drama — 4 db hits замість 1 071 200, запит 1b — 1 377 замість 571 486, а
відповідь та сама (51 фільм). Ціна — консистентність: кожен запис оцінки має оновити два-три
агрегати, а для видалення/зміни оцінки — відняти старе значення. Після вимірювання я ці поля
прибрав (крок 7), щоб інші частини працювали на схемі з частини 1; у реальній системі я б їх лишив.

Для запитів, де потрібні не агрегати, а фільтрація сусідів супервузла (як 5a), підходить
**Стратегія 4 (фільтрація через індекс перед обходом)**: якщо питання — «що з American Beauty
оцінили конкретні 50 користувачів», краще стартувати з цих користувачів через індекс і перевіряти
`Expand(Into)` до фільму, ніж розгортати 3 428 ребер фільму.

Чи жанрові вузли — супервузли і що з ними робити: так, у сенсі «вхідних воріт» у півграфа. Я б не
прибирав їх (питання 3 частини 1 пояснює, навіщо вони потрібні), але:
1) не починав би з них обхід до оцінок — аналітику по жанрах брав би з денормалізованих полів;
2) якщо з'явиться потреба фільтрувати «драми 1990-х», застосував би **Стратегію 1/2 з лекції —
проміжні вузли-агрегатори за часом**: `(:Movie)-[:IN]->(:GenreDecade {genre: 'Drama', decade: 1990})
-[:OF]->(:Genre)`. Тоді Drama розпадається на 9 менших вузлів, і запит по десятиліттю торкається
лише своєї частини (крок 8: у моїх даних Drama 1990-х — це 1 036 з 1 603 фільмів, бо датасет зібрано
в 2000 році, тож для свіжих фільмів виграш помірний, а для старших десятиліть — від 2 до 211 фільмів замість 1 603).
Шардування чи перехід на іншу СУБД для графа такого розміру не потрібні: максимальний ступінь
3 430 — це «керований» ступінь у термінах лекції.

## Частина 5. GDS: PageRank, Louvain, Dijkstra

Запити — `queries/part5_gds.cypher`, вивід — `outputs/part5_gds.txt`. Кроки 1-2 (матеріалізація
ребер і проєкція) та кроки очищення взяті з умови; мої — кроки 3+. Кожна секція наприкінці видаляє
проєкцію і тимчасові ребра (`CO_RATED`, `SIMILAR`) та записану властивість `community`, тож після
файлу в базі знову лише `RATED` і `HAS_GENRE`.

### 5.1. PageRank на графі фільмів

Крок 1 з умови створив 50 000 ребер `CO_RATED` (вага = кількість користувачів, які оцінили обидва
фільми на 4-5; вага від 157 до 1 960). Ребра отримали лише **794** з 3 883 фільмів: `LIMIT 50000`
бере найсильніші пари, а це пари популярних фільмів. Решта 3 089 фільмів — ізольовані вершини
проєкції з мінімальним PageRank 0.15 (= 1 − dampingFactor).

Мої кроки:

```cypher
// 3b: збіжність (stats)
CALL gds.pageRank.stats('movieGraph', {
  relationshipWeightProperty: 'weight', dampingFactor: 0.85, maxIterations: 100
})
YIELD ranIterations, didConverge, centralityDistribution
RETURN ranIterations, didConverge, ...;

// 3c: топ-15 (stream) поруч із популярністю
CALL gds.pageRank.stream('movieGraph', {
  relationshipWeightProperty: 'weight', dampingFactor: 0.85, maxIterations: 100
})
YIELD nodeId, score
WITH gds.util.asNode(nodeId) AS m, score
ORDER BY score DESC
LIMIT 15
...
```

Ваги враховані (`relationshipWeightProperty: 'weight'`): «голос» фільму сусідові пропорційний
кількості спільних фанатів. `maxIterations: 100` замість типових 20: з 50 ітераціями алгоритм не
зійшовся (`didConverge = false`), зі 100 — зійшовся за 88 ітерацій. Режим `stats` — щоб перевірити
збіжність, `stream` — щоб подивитися результат, нічого не записуючи в базу (за правилом з лекції).
Для кожного фільму з топу я додав `popularityRank` — місце за кількістю оцінок серед усіх 3 883
фільмів — і частку оцінок 4-5.

| movie | PageRank | оцінок | місце за популярністю | % оцінок 4-5 |
|---|---|---|---|---|
| American Beauty (1999) | 9.953 | 3 428 | 1 | 83.2 |
| Star Wars IV (1977) | 9.449 | 2 991 | 2 | 87.7 |
| Star Wars V (1980) | 9.413 | 2 990 | 3 | 83.9 |
| Raiders of the Lost Ark (1981) | 8.226 | 2 514 | 12 | 89.9 |
| Fargo (1996) | 7.286 | 2 513 | 13 | 82.5 |
| Silence of the Lambs (1991) | 6.979 | 2 578 | 10 | 87.4 |
| Godfather, The (1972) | 6.554 | 2 223 | 25 | 89.5 |
| … | | | | |
| Star Wars VI (1983) | 5.835 | 2 883 | 4 | 73.8 |

![PageRank: топ-12 фільмів і ребра CO_RATED з вагою ≥ 1000 між ними](screenshots/part5_pagerank_graph.png)

**Що означає високий PageRank для фільму в цьому графі? Це просто «популярний фільм»?**

Здебільшого так, але не лише. Перетин топ-50 за PageRank і топ-50 за кількістю оцінок 4-5 — 48 з 50
(крок 3d), тож у цьому графі PageRank дуже близький до популярності. Причина в самій побудові: вага
`CO_RATED` — це сирий лічильник спільних фанатів, і `LIMIT 50000` залишає лише найсильніші пари,
тобто пари хітів. Відмінності все ж є, і вони змістовні: високий PageRank означає «фільм, який
люблять ті самі люди, що люблять інші улюблені фільми» — центр смаку аудиторії, а не просто
кількість переглядів:

- `Godfather` (25-те місце за популярністю) і `Shawshank Redemption` (24-те) у PageRank — 7-ме і 9-те:
  їх оцінюють рідше, але майже завжди високо (89.5% і 91.9% оцінок 4-5), тому вони мають сильні
  ребра з усіма іншими хітами.
- `Star Wars VI` — 4-те місце за кількістю оцінок, але лише 13-те за PageRank: його дивилися всі, а
  високо оцінили лише 73.8% — ребра `CO_RATED` будуються тільки з оцінок 4-5.
- Крок 3e шукає фільми, у яких PageRank найбільше випереджає популярність: `The Sting` (84-те місце
  за PageRank проти 188-го за кількістю оцінок), `Rear Window`, `Citizen Kane`, `Chinatown`,
  `Apocalypse Now` — визнана класика, яку оцінює менше людей, але її фанати — це «ядро» аудиторії,
  що любить і решту центральних фільмів.

Щоб PageRank відрізнявся від популярності сильніше, ребра треба нормувати (Жаккар чи
lift замість сирого лічильника), інакше популярні фільми-супервузли з частини 4 домінують і тут.

### 5.2. Виявлення спільнот (Louvain)

**Відхилення:** крок 1 з порогом `>= 4` упав з помилкою пам'яті (див.
[відхилення](#відхилення-від-умови)), тому я застосував запасний варіант з умови — поріг `= 5`.
Тепер `SIMILAR` = «скільки фільмів обидва оцінили на 5».

```cypher
CALL gds.louvain.write('userSimilarity', {
  relationshipWeightProperty: 'weight', writeProperty: 'community', concurrency: 1
})
YIELD communityCount, modularity, ranLevels, nodePropertiesWritten
RETURN communityCount, round(modularity, 4) AS modularity, ranLevels, nodePropertiesWritten;
```

Режим `write` — бо номер спільноти потрібен далі у звичайних Cypher-запитах (жанровий профіль
кожної спільноти). `concurrency: 1` — щоб розбиття відтворювалося між запусками: у двох прогонах з
нуля я отримав однакові спільноти. Після аналізу властивість `community` видаляю.

Результати:
- Граф схожості покриває лише **1 470** з 6 040 користувачів (медіана — 300 оцінок, мінімум 51).
  Решта 4 570 не мають жодного ребра: 50 000 найсильніших пар — це пари «всеїдних» користувачів.
  Ці 4 570 користувачів Louvain повертає як 4 570 спільнот-одиночок, тому `communityCount = 4574`.
- Реальних спільнот — **4**, і всі великі: 765, 308, 297, 100 користувачів. Модулярність лише
  **0.1684** (один рівень), тобто кластери розмиті: щільність ребер усередині ненабагато вища,
  ніж у випадковому графі.

Топ-3 жанри за кількістю оцінок 4-5 (крок 4a) майже однакові всюди: Drama, Comedy, Action/Thriller —
просто тому, що це найбільші жанри. Тому я додав крок 4b — **lift**: частка жанру в «лайках»
спільноти, поділена на частку жанру в усіх «лайках» датасету (жанри з < 30 лайками в спільноті
не враховую), і крок 4c — найулюбленіші фільми спільноти.

| community | розмір | % жінок | топ-3 за кількістю | топ-3 за lift | улюблені фільми |
|---|---|---|---|---|---|
| 4276 | 765 | 23.4 | Drama, Comedy, Action | Documentary ×1.2, Drama ×1.08, Crime ×1.07 | Star Wars V, American Beauty, Star Wars IV, Fargo |
| 4168 | 308 | 27.6 | Drama, Comedy, Thriller | **Film-Noir ×1.74**, Documentary ×1.59, Musical ×1.43 | Godfather, Casablanca, Annie Hall, Chinatown, North by Northwest |
| 3557 | 297 | 19.5 | Comedy, Action, Drama | **Children's ×1.29, Action ×1.27, Adventure ×1.25** | Star Wars V, IV, Raiders of the Lost Ark, Star Wars VI, Matrix |
| 1979 | 100 | 19.0 | Drama, Comedy, Action | **Documentary ×2.1**, Crime ×1.21, Drama ×1.2 | American Beauty, Fargo, L.A. Confidential, Being John Malkovich, Pulp Fiction |

![Louvain: по 10 найзв'язніших користувачів з кожної спільноти](screenshots/part5_louvain_graph.png)

**1. Чи відповідають кластери інтуїтивним групам?** Частково так:
- 4168 — **«цінителі класики»**: Film-Noir у 1.74 раза частіше, ніж у середньому, улюблені —
  Godfather, Casablanca, Annie Hall, Chinatown; і вони старші (медіанна вікова група 35, у решти 25);
- 3557 — **«любителі блокбастерів і пригод»**: Action, Adventure, Children's вище норми,
  улюблені — Star Wars, Raiders, Matrix;
- 1979 — **«синефіли сучасного авторського кіно»**: документалістика ×2.1, кримінал, улюблені —
  Fargo, L.A. Confidential, Being John Malkovich, Pulp Fiction; це найактивніші користувачі
  (медіана 485 оцінок);
- 4276 — найбільша і найменш виразна група (усі lift ≤ 1.2): **«мейнстрим»** — ті, хто ставить 5 усім
  головним хітам.

Але межі слабкі (модулярність 0.17), а 4 570 з 6 040 користувачів у кластери взагалі не потрапили —
це наслідок не алгоритму, а побудови графа з умови (`ORDER BY weight DESC LIMIT 50000` по сирому
лічильнику). Для справжньої сегментації я б будував `SIMILAR` як top-k сусідів за Жаккаром для
**кожного** користувача (як у запиті 5), тоді в граф потрапили б усі.

**2. Як я це перевірив?** Не «на око» за назвами: (1) порахував абсолютні топ-3 жанри і побачив, що
вони однакові в усіх кластерах — отже за ними кластери не розрізнити; (2) порахував lift відносно
всього датасету — він показує, чим кластер відрізняється від середнього; (3) подивився на
найулюбленіші фільми кожного кластера і на демографію (стать, медіанна вікова група, активність).
Висновки «класика / блокбастери / авторське кіно» сходяться за всіма трьома ознаками.

### 5.3. Найкоротший шлях між користувачами (Dijkstra)

Матеріалізація і проєкція — як у Louvain (той самий поріг `= 5`). Мої кроки: компоненти зв'язності
(WCC), Dijkstra для 6 пар і середня довжина шляху по всіх парах через Delta-Stepping
(`gds.allShortestPaths.delta.stream` — найкоротші шляхи від одного джерела до всіх).

```cypher
UNWIND [[4169, 1680], [889, 4448], [1941, 2063], [4277, 1150], [27, 2894], [2837, 5535]] AS pair
MATCH (source:User {userId: pair[0]}), (target:User {userId: pair[1]})
CALL gds.shortestPath.dijkstra.stream('userGraph', {sourceNode: source, targetNode: target})
YIELD totalCost, nodeIds
RETURN source.userId AS fromUser, target.userId AS toUser, toInteger(totalCost) AS hops,
       size(nodeIds) - 2 AS intermediateUsers,
       [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path;
```

Ваги я свідомо **не** передаю в Dijkstra: він мінімізує суму ваг, а `weight` тут — сила схожості
(кількість спільних п'ятірок). З нею як «вартістю» алгоритм обирав би шляхи через найслабші
зв'язки — протилежне до сенсу. Без ваги кожне ребро коштує 1, і `totalCost` = кількість кроків,
що й потрібно для питання про «рукостискання». (Якби потрібна була зважена версія, вартістю мала б
бути `1 / weight`.)

| пара | кроків | проміжних користувачів | шлях |
|---|---|---|---|
| 4169 → 1680 | 1 | 0 | 4169, 1680 |
| 889 → 4448 | 1 | 0 | 889, 4448 |
| 1941 → 2063 | 2 | 1 | 1941, **4277**, 2063 |
| 4277 → 1150 | 2 | 1 | 4277, 1015, 1150 |
| 27 → 2894 | 4 | 3 | 27, 4169, 10, 3414, 2894 |
| 2837 → 5535 | 5 | 4 | 2837, 1272, 549, **4277**, 5376, 5535 |

![Dijkstra: найдовший найкоротший шлях 2837 → 5535](screenshots/part5_dijkstra_path.png)

Середня довжина шляху (крок 3c) по всіх 2 159 430 впорядкованих парах із 1 470 користувачів графа
(WCC: усі вони в одній компоненті):

| кроків | пар |
|---|---|
| 1 | 100 000 |
| 2 | 1 833 380 |
| 3 | 224 316 |
| 4 | 1 732 |
| 5 | 2 |

Середнє — **2.059**, медіана — 2, 90-й перцентиль — 3, діаметр — 5.

**1. Наскільки тісний цей світ?** Дуже тісний. 85% пар з'єднані через одного посередника
(2 кроки), 99.9% — не далі ніж за 3 кроки. Причина видна в шляхах: через «хаб» userId 4277 (1 281
ребро `SIMILAR`; це той самий користувач з 571 п'ятіркою з запиту 2) проходять і шлях 1941 → 2063, і
найдовший шлях 2837 → 5535. Хаби графа схожості — це «всеїдні» супервузли-користувачі з частини 4.
Те саме видно і в повному двочастковому графі з частини 3: між будь-якими двома з 6 040
користувачів не більше 2 «кроків» через фільми (довжина шляху ≤ 4).

**2. Середня довжина і «шість рукостискань».** Середня довжина 2.06, максимум 5 — гіпотеза
«шести рукостискань» не просто підтверджується, тут світ ще тісніший: максимум 5 кроків навіть у
розрідженому графі з 50 000 найсильніших зв'язків. Але я б не переоцінював це: граф схожості
відібрано за найсильнішими зв'язками найактивніших користувачів, тож він штучно щільний; і
4 570 користувачів, які в нього не потрапили, мають нескінченну відстань у цьому графі.

## Частина 6. Аналіз і висновки

### 1. Граф vs SQL

Найважче в SQL виражаються запити 5 і 6.

**Запит 6 (найкоротший ланцюжок)** в SQL пишеться лише через рекурсивний CTE, і він не масштабується:

```sql
WITH RECURSIVE reach(userId, depth) AS (
    SELECT 1, 0
    UNION
    SELECT r2.userId, reach.depth + 1
    FROM reach
    JOIN ratings r1 ON r1.userId  = reach.userId     -- користувач -> його фільми
    JOIN ratings r2 ON r2.movieId = r1.movieId       -- фільм -> інші користувачі
    WHERE reach.depth < 3
)
SELECT MIN(depth) * 2 AS path_length FROM reach WHERE userId = 2204;
```

Тут немає ні «зупинитися, коли знайдено ціль», ні двонаправленого пошуку: СУБД розгортає всі шляхи
пошарово, а `UNION` прибирає дублікати лише для однакових `(userId, depth)`. Я виміряв, наскільки
росте проміжний результат (`part6_sql.py`, `outputs/part6_sql.txt`): перший self-join від
користувача 1 — 60 199 рядків (5 900 різних користувачів), другий крок від цього фронту — вже
**812 745 317** рядків join. Neo4j для того самого питання робить двонаправлений BFS по списках
суміжності (index-free adjacency) і зупиняється на першій зустрічі фронтів: запит 6b виконується за
десятки мілісекунд. Повернути сам шлях (а не лише довжину) в SQL — ще складніше: треба тягнути
масив вершин у рекурсії.

**Запит 5 (рекомендації)** у SQL написати можна — я переписав його і перевірив у SQLite на тих самих
CSV, результат ідентичний (той самий топ-10 з балами 3.191 … 1.868):

```sql
WITH params AS (SELECT 1 AS target_id, 4 AS like_threshold, 5 AS min_shared, 30 AS k),
likes AS (
    SELECT r.userId, r.movieId FROM ratings r, params p WHERE r.rating >= p.like_threshold
),
like_counts AS (SELECT userId, COUNT(*) AS n FROM likes GROUP BY userId),
shared AS (
    SELECT o.userId AS other_id, COUNT(*) AS shared
    FROM likes t
    JOIN likes o ON o.movieId = t.movieId AND o.userId <> t.userId
    WHERE t.userId = (SELECT target_id FROM params)
    GROUP BY o.userId
    HAVING COUNT(*) >= (SELECT min_shared FROM params)
),
neighbours AS (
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
LIMIT 10;
```

Чесний висновок: з індексами `(userId, rating, movieId)` і `(movieId, rating, userId)` SQLite виконав
його за 0.11 с — для фіксованої глибини 3 хопи SQL не повільний. Різниця в іншому: у Cypher обхід
`(target)-[]->(m)<-[]-(other)-[]->(rec)` записаний так, як я про нього думаю, а в SQL це три
self-join однієї таблиці `ratings` під різними псевдонімами плюс п'ять CTE. Кожен новий хоп (наприклад,
«фільми того самого режисера, якого люблять сусіди») — ще один join і ще один CTE. Граф виграє тоді,
коли глибина обходу змінна або заздалегідь невідома (запит 6), а не просто велика.

### 2. Де граф програє

- **Агрегації по всьому датасету.** Запит 4 (середнє по жанрах) у Neo4j читає всі 1 000 209 ребер
  `RATED` по одному через обхід (у частині 4 середнє для однієї лише Drama коштувало
  1 071 200 db hits). У SQL це `SELECT genre, AVG(rating) … GROUP BY genre` по таблиці, а в
  колонковому сховищі (ClickHouse, DuckDB) — послідовне читання двох стовпців. Для звітів на кшталт
  «середня оцінка за місяцями», «розподіл оцінок за віковими групами» обхід графа нічого не дає —
  зв'язки там не використовуються.
- **Експорт і масові вибірки.** «Вивантажити всі оцінки за 2000 рік у CSV» — це скан таблиці з
  індексом по `timestamp`. У моїй схемі `timestamp` — властивість ребра, і щоб знайти оцінки за
  період, Neo4j мусить перебрати ребра або мати relationship-індекс, який рідко використовують.
- **Масове завантаження і зміни.** 1 000 209 ребер ішли 101 транзакцією з `MERGE` і блокуваннями
  вузлів, `parallel: true` небезпечний. `COPY ratings FROM 'ratings.csv'` у PostgreSQL робить те саме
  однією командою без блокувань рядків, бо в рядку таблиці немає вказівників на сусідів.
- **Запит 2** («п'ятірки > 50») — це `GROUP BY userId HAVING COUNT(*) > 50` по одній таблиці,
  граф тут нічого не додає.
- **Пам'ять для обчислень над усім графом.** Матеріалізація `SIMILAR` з порогом `>= 4` не вмістилася
  в ліміт транзакції 1.4 GiB (частина 5): Neo4j тримав мільйони пар у купі JVM. Такі масові
  попарні обчислення природніше робити батч-обробкою (Spark, DuckDB) і в граф класти лише результат.

Тобто для MovieLens розумна архітектура — реляційне або колонкове сховище як джерело правди для
оцінок і звітів, а граф — для рекомендацій і пошуку зв'язків.

### 3. Покращення схеми

**Покращення 1: денормалізовані агрегати на `Movie` і `Genre`** (`ratingCount`, `ratingSum`;
для жанру ще `movieCount`). Прискорює запити 1 і 4. Виміряно в частині 4 (кроки 6c-6e):
запит 1b — 571 486 → 1 377 db hits з тим самим результатом (51 фільм); середня оцінка жанру —
1 071 200 → 4 db hits; увесь запит 4 стає читанням 18 вузлів жанрів. Ціна — оновлювати два
лічильники при кожній новій оцінці.

**Покращення 2: окремий тип ребра `LIKED` для оцінок 4-5** (паралельно з `RATED`). Прискорює запити
3 і 5, які фільтрують саме «високі» оцінки. Зараз Neo4j для кожного ребра `RATED` читає властивість
`rating`, щоб відкинути оцінки 1-3; з `LIKED` фільтр стає частиною обходу (у щільних вузлах ребра
згруповані за типом, тож оцінки 1-3 навіть не торкаються), а розмір множини «лайків» — це ступінь
вузла `COUNT { (u)-[:LIKED]->() }`, який читається без обходу. Це прямо принцип з лекції «тип ребра
і лейбл — для фільтрації». Виміряно (`queries/part6_improvements.cypher`,
`outputs/part6_improvements.txt`): створив 575 281 ребро `LIKED`, і

| запит | RATED + фільтр | LIKED | результат |
|---|---|---|---|
| 3 (спільні високі оцінки 1 і 2) | 417 db hits | 173 db hits | той самий: 6 фільмів |
| 5 (рекомендації для userId 1) | 2 233 180 db hits | 187 043 db hits | той самий топ-10 |

Запит 5 став у 12 разів дешевшим. Ціна — +575 281 ребро (+57% до кількості ребер) і логіка
застосунку: при зміні оцінки з 4 на 2 треба видалити `LIKED`. Після виміру я ребра прибрав.

Ще одне покращення, яке я б зробив у продакшені, — заздалегідь порахований top-k граф
`(:User)-[:SIMILAR {jaccard}]->(:User)` (оновлюється батчем раз на добу): тоді запит 5 зводиться до
двох хопів `(target)-[:SIMILAR]->(other)-[:LIKED]->(rec)` без обчислення схожості на льоту.

## Відхилення від умови

1. **`convert.py`: `\\` → `\`.** У тексті умови після конвертації з HTML рядки
   `with open(...) as f_in, \\` містять подвійний бекслеш. У Python `\\` перед переносом рядка — це
   `SyntaxError: unexpected character after line continuation character`. Я лишив одиночний `\` (як
   задумано), решта коду без змін. `.dat`-файли кладу в корінь проєкту поруч з `convert.py`, бо він
   відкриває їх за відносним шляхом.
2. **`docker-compose.yml` відновлено з відступами.** У тексті умови YAML втратив відступи і пробіли
   після `:` і `-`, тому файл у такому вигляді не парситься. Я відновив структуру без змін значень:
   той самий образ `neo4j:5.18-community`, ім'я контейнера, порти, пароль, плагіни APOC і GDS,
   дозволи процедур, heap 512m/2G, томи і `./import`. Запуск — `docker compose up -d` (Compose v2;
   `docker-compose` v1 — та сама команда).
3. **Частина 5.2/5.3: поріг `>= 4` → `= 5` у матеріалізації `SIMILAR`.** Крок 1 з умови з порогом `>= 4`
   упав через ~106 с з помилкою
   `The allocation of an extra 2.0 MiB would use more than the limit 1.4 GiB ...
   dbms.memory.transaction.total.max threshold reached` (`outputs/part5_similar_ge4_error.txt`).
   Причина — `EagerAggregation` по парах `(u1, u2)`: для порогу 4 це ~190 млн проміжних шляхів
   «користувач-фільм-користувач», які групуються в мільйони пар в одній транзакції, а ліміт
   транзакції — 70% від heap 2G з умови. Я скористався запасним варіантом, який дає сама умова
   («підвищте поріг рейтингу з >= 4 до = 5»): з `= 5` крок виконується за ~54 с. Збільшувати heap я не
   став, щоб не змінювати конфігурацію з умови. Для `CO_RATED` (5.1) поріг `>= 4` працює як є: там
   планувальник групує результат упорядковано по фільму (`OrderedAggregation`) і не тримає всі пари
   в пам'яті.
4. **`size((n)--())` → `COUNT { (n)--() }`** у запиті на супервузли. Синтаксис з лекції в Neo4j 5
   більше не підтримується; `COUNT {}` дає той самий ступінь вузла.
5. **Додаткові файли** поза структурою з умови: `run_cypher.py` (запускає .cypher-файли і зберігає
   вивід), `verify_pandas.py` (незалежна перевірка), `part6_sql.py` (перевірка SQL-еквівалента),
   `queries/part6_improvements.cypher` (вимір покращення схеми), `requirements.txt`.
