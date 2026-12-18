"""Незалежна перевірка результатів частин 2-3 через pandas/numpy (без Neo4j).

Використання:
    python verify_pandas.py > outputs/verification_pandas.txt
Читає ті самі import/*.csv, що й Neo4j.
"""
import numpy as np
import pandas as pd

pd.set_option('display.width', 200)
pd.set_option('display.max_columns', 20)
pd.set_option('display.max_colwidth', 70)

movies = pd.read_csv('import/movies.csv')
users = pd.read_csv('import/users.csv')
ratings = pd.read_csv('import/ratings.csv')

print('== Частина 2: кількості ==')
genres = movies.assign(genre=movies.genres.str.split('|')).explode('genre')
print('users', len(users), '| movies', len(movies), '| ratings', len(ratings))
print('genres', genres.genre.nunique(), '| HAS_GENRE', len(genres))
print('дублікатів (userId, movieId):', ratings.duplicated(['userId', 'movieId']).sum())

print('\n== Пастки даних ==')
t = movies.title
print('назв з не-ASCII символами:', int(t.map(lambda x: any(ord(c) > 127 for c in x)).sum()))
print('назв з комою:', int(t.str.contains(',').sum()), '| з лапками:', int(t.str.contains('"').sum()),
      '| з бекслешем:', int(t.str.contains('\\', regex=False).sum()))
print('назв, що закінчуються на (YYYY):', int(t.str.strip().str.contains(r'\(\d{4}\)$').sum()))
print('жанрів на фільм:', movies.genres.str.split('|').map(len).value_counts().sort_index().to_dict())
print("фільмів з жанром Children's:", int((genres.genre == "Children's").sum()))
print('фільмів без жодної оцінки:', len(set(movies.movieId) - set(ratings.movieId)))
per_movie = ratings.groupby('movieId').size()
per_user = ratings.groupby('userId').size()
print('оцінок на фільм (серед оцінених): медіана', per_movie.median(), '| оцінок на користувача: min',
      int(per_user.min()), 'медіана', per_user.median())
print('стандартне відхилення всіх оцінок:', round(ratings.rating.std(ddof=0), 3))
print('ratings.csv відсортований за userId:', bool(ratings.userId.is_monotonic_increasing))

stats = ratings.groupby('movieId').rating.agg(n='size', s='sum')
stats['avg'] = stats.s / stats.n
stats = stats.join(movies.set_index('movieId').title)

print('\n== Запит 1a/1b: Thriller, avg > 4.0 ==')
thr = stats[stats.index.isin(genres[genres.genre == 'Thriller'].movieId)]
lit = thr[thr.avg > 4.0]
print('буквально (без порогу):', len(lit), '| з порогом n >= 100:', int((lit.n >= 100).sum()))
print('фільми з avg > 4.0 і n < 100:')
print(lit[lit.n < 100][['title', 'avg', 'n']].round(3).to_string())
print('top-5:')
print(lit.sort_values(['avg', 'n'], ascending=False).head(5)[['title', 'avg', 'n']].round(3).to_string())

print('\n== Запит 1c: усі фільми з avg > 4.0 за кількістю оцінок ==')
allhi = stats[stats.avg > 4.0]
print('усього', len(allhi), '| n<10:', int((allhi.n < 10).sum()),
      '| 10-99:', int(((allhi.n >= 10) & (allhi.n < 100)).sum()), '| >=100:', int((allhi.n >= 100).sum()))

print('\n== Запит 2: користувачі з > 50 п\'ятірками ==')
fives = ratings[ratings.rating == 5].groupby('userId').size()
print('> 50:', int((fives > 50).sum()), '| рівно 50:', int((fives == 50).sum()), '| max:', int(fives.max()),
      '| userId з max:', int(fives.idxmax()))

print('\n== Запит 3: спільні високі оцінки користувачів 1 і 2 ==')
r1 = ratings[(ratings.userId == 1) & (ratings.rating >= 4)]
r2 = ratings[(ratings.userId == 2) & (ratings.rating >= 4)]
both = r1.merge(r2, on='movieId').merge(movies, on='movieId')
print(len(both), 'фільмів:', sorted(both.title))

print('\n== Запит 4: жанри ==')
g = ratings.merge(genres[['movieId', 'genre']], on='movieId')
gstat = g.groupby('genre').rating.agg(avgRating='mean', numRatings='size', stdDev=lambda x: x.std(ddof=0))
gstat['pctHigh'] = g.assign(h=g.rating >= 4).groupby('genre').h.mean() * 100
print(gstat.sort_values('avgRating', ascending=False).round(3).to_string())

print('\n== Запит 5: рекомендації для userId = 1 (Жаккар, k = 30) ==')
likes = ratings[ratings.rating >= 4]
like_sets = likes.groupby('userId').movieId.apply(set)
target = like_sets[1]
rows = []
for uid, s in like_sets.items():
    if uid == 1:
        continue
    shared = len(target & s)
    if shared >= 5:
        rows.append((uid, shared / (len(target) + len(s) - shared)))
nb = pd.DataFrame(rows, columns=['userId', 'sim']).sort_values(['sim', 'userId'], ascending=[False, True]).head(30)
seen = set(ratings[ratings.userId == 1].movieId)
cand = likes[likes.userId.isin(nb.userId) & ~likes.movieId.isin(seen)].merge(nb, on='userId')
rec = cand.groupby('movieId').agg(score=('sim', 'sum'), supporters=('userId', 'size')).join(
    movies.set_index('movieId').title)
print(rec.sort_values(['score', 'supporters', 'title'], ascending=[False, False, True]).head(10).round(3).to_string())

print('\n== Користувачі з прикладів (запити 3, 5, 6) ==')
occ = {1: 'academic/educator', 3: 'clerical/admin', 10: 'K-12 student', 16: 'self-employed'}
for uid in (1, 2, 2204):
    u = users.set_index('userId').loc[uid]
    own = ratings[ratings.userId == uid].merge(movies, on='movieId')
    decade = (own.title.str.extract(r'\((\d{4})\)$')[0].astype(int) // 10 * 10).value_counts().head(2).to_dict()
    top_g = own.assign(g=own.genres.str.split('|')).explode('g').g.value_counts().head(3).to_dict()
    print(f'userId {uid}: {u.gender}, ageGroup {u.age}, occupation {u.occupation} ({occ.get(u.occupation, "")}),'
          f' оцінок {len(own)}, десятиліття {decade}, жанри {top_g}')

print('\n== Запит 6: відстані між користувачами у двочастковому графі User-Movie ==')
R = np.zeros((ratings.userId.max(), ratings.movieId.max()), dtype=np.float32)
R[ratings.userId - 1, ratings.movieId - 1] = 1
A = (R @ R.T) > 0          # є хоча б один спільний фільм = шлях довжини 2
np.fill_diagonal(A, False)
n = A.shape[0]
pairs = n * (n - 1) // 2
no_common = (pairs * 2 - int(A.sum())) // 2
A2 = (A.astype(np.float32) @ A.astype(np.float32)) > 0
within4 = A | A2
np.fill_diagonal(within4, True)
print('пар користувачів:', pairs)
print('довжина 2 (є спільний фільм):', pairs - no_common, f'({100 * (pairs - no_common) / pairs:.1f}%)')
print('довжина 4 (спільного фільму немає):', no_common, f'({100 * no_common / pairs:.1f}%)')
print('пар, далі ніж 4:', int((~within4).sum()) // 2)
print('спільні фільми 1 і 2:', int(R[0] @ R[1]), '| 1 і 2204:', int(R[0] @ R[2203]))
print('користувачів, спільних для 1 і 2204 (посередники):', int((A[0] & A[2203]).sum()))
reach = A.sum(1)
print('користувач з найменшою кількістю «сусідів»:', int(reach.argmin()) + 1, '->', int(reach.min()))
