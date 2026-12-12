package com.must.orbit.orbit

import org.json.JSONArray
import org.json.JSONObject
import java.security.SecureRandom
import java.util.Random

/** Tasks are generated once; retries and state reads never reshuffle them. */
internal object OrbitStrongTasks {
    // StandardMessageCodec may deliver an Int or Long. Never truncate a
    // fraction or a 64-bit value into a different, potentially correct answer.
    fun parseAnswer(raw: Any?): Int? = when (raw) {
        is Int -> raw.takeIf { it >= 0 }
        is Long -> raw.takeIf { it in 0..Int.MAX_VALUE.toLong() }?.toInt()
        else -> null
    }

    private fun expected(q: JSONObject): Int? {
        val a = parseAnswer(q.opt("a"))?.toLong() ?: return null
        val b = parseAnswer(q.opt("b"))?.toLong() ?: return null
        return parseAnswer(when (q.optString("operator", if (q.optBoolean("subtract")) "subtract" else "add")) {
            "multiply" -> a * b
            "subtract" -> a - b
            "add" -> a + b
            else -> return null
        })
    }

    fun arithmeticAnswer(q: JSONObject): Int = requireNotNull(expected(q))
    private fun arithmetic(settings: JSONObject, random: Random): JSONObject {
        val difficulty=settings.optString("arithmeticDifficulty", "medium")
        val operation=random.nextInt(if(difficulty=="simple") 2 else 3)
        val multiply=operation==2
        var a=if(difficulty=="hard" && !multiply) 100+random.nextInt(900) else 10+random.nextInt(if(difficulty=="simple") 80 else 90)
        var b=when {
            difficulty=="simple" -> 1+random.nextInt(9)
            difficulty=="hard" && !multiply -> 100+random.nextInt(900)
            difficulty=="hard" -> 10+random.nextInt(90)
            multiply -> 2+random.nextInt(8)
            else -> 10+random.nextInt(90)
        }
        if(operation==1 && a<b) { val temp=a; a=b; b=temp }
        val q=JSONObject().put("type","arithmetic").put("a",a).put("b",b)
            .put("operator",if(multiply) "multiply" else if(operation==1) "subtract" else "add").put("subtract",operation==1)
        val count=when(settings.optString("arithmeticAnswerMode","input")) { "choice3" -> 3; "choice6" -> 6; else -> 0 }
        val values=mutableListOf<Int>()
        if(count>0) {
            val answer=arithmeticAnswer(q); values.add(answer)
            val spread=maxOf(6,answer/8)
            repeat(50) {
                if(values.size<count) {
                    val candidate=answer+(if(random.nextBoolean()) 1 else -1)*(1+random.nextInt(spread))
                    if(candidate>=0 && candidate !in values) values.add(candidate)
                }
            }
            var delta=1
            while(values.size<count) { val candidate=answer+delta++; if(candidate !in values) values.add(candidate) }
            java.util.Collections.shuffle(values,random)
        }
        return q.put("choices",JSONArray(values))
    }
    fun create(settings: JSONObject, random: Random = SecureRandom()): JSONArray {
        val mode=settings.optString("dismissTask","arithmetic")
        val rounds=settings.optInt(when(mode) { "sequence" -> "sequenceRounds"; "mixed" -> "mixedRounds"; else -> "arithmeticRounds" },2).coerceIn(1,10)
        val count=settings.optInt("sequenceNumberCount",6).coerceIn(4,25)
        return JSONArray().apply {
            repeat(rounds) {
                val sequence=mode=="sequence" || (mode=="mixed" && random.nextBoolean())
                if(sequence) {
                    val numbers=(1..count).toMutableList(); java.util.Collections.shuffle(numbers,random)
                    put(JSONObject().put("type","sequence").put("numberCount",count).put("numbers",JSONArray(numbers)))
                } else put(arithmetic(settings,random))
            }
        }
    }
    fun initialize(state: JSONObject, tasks: JSONArray) {
        state.put("tasks",tasks).put("taskIndex",0).put("taskProgress",0)
        val questions=JSONArray()
        for(i in 0 until tasks.length()) if(tasks.getJSONObject(i).getString("type")=="arithmetic") questions.put(tasks.getJSONObject(i))
        state.put("questions",questions)
        state.put("numbers",tasks.getJSONObject(0).optJSONArray("numbers") ?: JSONArray())
    }
    private fun matches(q: JSONObject, input: Int): Boolean {
        val choices = q.optJSONArray("choices")
        return input == expected(q) && (choices == null || choices.length() == 0 ||
            (0 until choices.length()).any { parseAnswer(choices.opt(it)) == input })
    }

    fun answer(state: JSONObject, input: Int) {
        if (input < 0 || state.optString("phase") != "task") return
        val progress = state.optInt("progress")
        if (progress < 0) return
        val tasks = state.optJSONArray("tasks")
        if (tasks == null || tasks.length() == 0) return answerLegacy(state, input, progress)
        val index = state.optInt("taskIndex")
        val task = tasks.optJSONObject(index) ?: return
        val sequence = task.optString("type") == "sequence"
        val step = state.optInt("taskProgress")
        // The grid shown to the user is the source of truth for persisted
        // sessions with a missing or stale numberCount.
        val count = task.optJSONArray("numbers")?.length() ?: 0
        if (sequence && (count !in 4..25 || step !in 0 until count || input in 1..step)) return
        val correct = if (sequence) input == step + 1 else matches(task, input)
        state.put("wrong", !correct)
        if (!correct) return
        state.put("progress", progress + 1)
        if (sequence && step + 1 < count) {
            state.put("taskProgress", step + 1)
            return
        }
        state.put("taskIndex", index + 1).put("taskProgress", 0)
        state.put("numbers", tasks.optJSONObject(index + 1)?.optJSONArray("numbers") ?: JSONArray())
        if (index + 1 == tasks.length()) state.put("phase", "completed")
    }

    private fun answerLegacy(state: JSONObject, input: Int, progress: Int) {
        val settings = state.optJSONObject("settings")
        if (settings?.optString("dismissTask") == "sequence") {
            val count = state.optJSONArray("numbers")?.length()?.takeIf { it > 0 } ?: 6
            val rounds = settings.optInt("sequenceRounds", 2).coerceIn(1, 10)
            val step = progress % count
            if (count !in 4..25 || progress >= rounds * count || input in 1..step) return
            state.put("wrong", input != step + 1)
            if (input != step + 1) return
            if (progress + 1 == count * rounds) state.put("phase", "completed")
            else if (step + 1 == count) state.put("numbers", JSONArray((1..count).shuffled(SecureRandom())))
        } else {
            val questions = state.optJSONArray("questions") ?: return
            val question = questions.optJSONObject(progress) ?: return
            val correct = matches(question, input)
            state.put("wrong", !correct)
            if (!correct) return
            if (progress + 1 == questions.length()) state.put("phase", "completed")
        }
        state.put("progress", progress + 1)
    }
}
