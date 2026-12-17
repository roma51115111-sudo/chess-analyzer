// Граница «бесплатно / Pro» для тренировки по своим ошибкам.
// Всё в константах: чтобы сдвинуть границу, достаточно поправить одну строку.
//
// Бесплатно всегда: повторения по интервалам (без ограничений), серия, дневная цель, счётчики.
// Ограничивается только приток НОВЫХ задач, а не повторения.

/// Сколько новых задач в день в бесплатной версии. В Pro предела нет.
const int kFreeNewPerDay = 5;

/// null — без предела.
const int? kProNewPerDay = null;

// Что на экране «Прогресс» открыто без Pro (true) или закрыто (false).
// Счётчики «освоено из всего» и «трудных» открыты всегда.
const bool kFreeProgressForecast = false; // столбики «сколько задач вернётся»
const bool kFreeProgressAccuracy = false; // точность с первой попытки по неделям
const bool kFreeProgressCalendar = true; // календарь 5 недель: это та же серия, что и в «Сегодня»
const bool kFreeProgressTopics = false; // освоено по темам
const bool kFreeProgressHardList = false; // список самых трудных задач

// Серия: заморозка и пауза только в Pro (числа заморозок и паузы — в training_log.dart).
const bool kFreeFreeze = false;
const bool kFreePause = false;

/// Лимит новых задач в день для данного тарифа (null — без предела).
int? newPerDayLimit(bool isPro) => isPro ? kProNewPerDay : kFreeNewPerDay;

bool progressForecastAllowed({required bool isPro}) => isPro || kFreeProgressForecast;
bool progressAccuracyAllowed({required bool isPro}) => isPro || kFreeProgressAccuracy;
bool progressCalendarAllowed({required bool isPro}) => isPro || kFreeProgressCalendar;
bool progressTopicsAllowed({required bool isPro}) => isPro || kFreeProgressTopics;
bool progressHardListAllowed({required bool isPro}) => isPro || kFreeProgressHardList;
bool freezeAllowed({required bool isPro}) => isPro || kFreeFreeze;
bool pauseAllowed({required bool isPro}) => isPro || kFreePause;
