package com.must.orbit.orbit

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.Random

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32])
class OrbitStrongTasksTest {
    @Test fun platformAnswersAreCheckedBeforeIntegerConversion() {
        for (raw in listOf(null, false, -1, "12", 0.5, 1.0, 4294967297L, Long.MAX_VALUE)) {
            assertNull(OrbitStrongTasks.parseAnswer(raw))
        }
        assertEquals(0, OrbitStrongTasks.parseAnswer(0))
        assertEquals(10123, OrbitStrongTasks.parseAnswer(10123L))
    }
    @Test fun mixedTransitionsUseOnlyCurrentTaskAndIgnoreCompletedSequenceTaps() {
        val state = JSONObject().put("phase", "task")
        val arithmetic = JSONObject().put("type", "arithmetic").put("a", 7).put("b", 6)
            .put("operator", "multiply").put("choices", JSONArray("[41,42,43]"))
        val sequence = JSONObject().put("type", "sequence").put("numberCount", 6)
            .put("numbers", JSONArray("[3,1,4,2]"))
        OrbitStrongTasks.initialize(state, JSONArray().put(arithmetic).put(sequence).put(arithmetic))
        OrbitStrongTasks.answer(state, 42)
        assertEquals(1, state.getInt("taskIndex"))
        assertEquals(4, state.getJSONArray("numbers").length())
        OrbitStrongTasks.answer(state, 1)
        OrbitStrongTasks.answer(state, 1)
        assertFalse(state.getBoolean("wrong"))
        assertEquals(1, state.getInt("taskProgress"))
        for (n in 2..4) OrbitStrongTasks.answer(state, n)
        assertEquals(2, state.getInt("taskIndex"))
        assertEquals(0, state.getInt("taskProgress"))
        assertEquals(0, state.getJSONArray("numbers").length())
        OrbitStrongTasks.answer(state, 42)
        assertEquals("completed", state.getString("phase"))
    }
    @Test fun legacyTasksHonorPersistedLengthsOperationsAndChoices() {
        val legacy = JSONObject().put("phase", "task").put("tasks", JSONArray())
            .put("settings", JSONObject().put("dismissTask", "sequence").put("sequenceRounds", 2))
            .put("numbers", JSONArray("[3,1,4,2]")).put("progress", 3)
        OrbitStrongTasks.answer(legacy, 4)
        assertEquals(4, legacy.getJSONArray("numbers").length())
        for (n in 1..4) OrbitStrongTasks.answer(legacy, n)
        assertEquals("completed", legacy.getString("phase"))

        val q = JSONObject().put("a", 7).put("b", 6).put("operator", "multiply")
            .put("choices", JSONArray("[42.5,4294967338,41]"))
        val arithmetic = JSONObject().put("phase", "task").put("progress", 0)
            .put("questions", JSONArray().put(q).put(JSONObject().put("a", 8).put("b", 5).put("subtract", true)))
        OrbitStrongTasks.answer(arithmetic, 42)
        assertEquals(0, arithmetic.getInt("progress"))
        q.put("choices", JSONArray("[42,43,44]"))
        OrbitStrongTasks.answer(arithmetic, 42)
        OrbitStrongTasks.answer(arithmetic, 3)
        assertEquals("completed", arithmetic.getString("phase"))
        arithmetic.put("phase", "task").put("progress", 20)
        OrbitStrongTasks.answer(arithmetic, 42)
        assertEquals(20, arithmetic.getInt("progress"))
    }
    @Test fun difficultyAndChoicesAreValidAndStable() {
        for (difficulty in listOf("simple", "medium", "hard")) for (mode in listOf("input", "choice3", "choice6")) {
            val settings=JSONObject().put("arithmeticDifficulty",difficulty).put("arithmeticAnswerMode",mode).put("arithmeticRounds",10)
            val operations=mutableSetOf<String>()
            for(seed in 0L..20L) {
                val tasks=OrbitStrongTasks.create(settings,Random(seed))
                for(i in 0 until tasks.length()) {
                    val q=tasks.getJSONObject(i);val a=q.getInt("a");val b=q.getInt("b");val op=q.getString("operator");operations.add(op)
                    if(difficulty=="simple") { assertTrue(a in 10..89);assertTrue(b in 1..9);assertNotEquals("multiply",op) }
                    else if(difficulty=="hard" && op!="multiply") { assertTrue(a in 100..999);assertTrue(b in 100..999) }
                    else { assertTrue(a in 10..99);assertTrue(b in if(difficulty=="medium" && op=="multiply") 2..9 else 10..99) }
                    val answer=OrbitStrongTasks.arithmeticAnswer(q);assertTrue(answer>=0)
                    val choices=q.getJSONArray("choices");val values=(0 until choices.length()).map { choices.getInt(it) }
                    assertEquals(when(mode){"choice3"->3;"choice6"->6;else->0},values.size)
                    assertEquals(values.size,values.toSet().size)
                    if(values.isNotEmpty()) assertTrue(answer in values)
                }
            }
            assertEquals(if(difficulty=="simple") setOf("add","subtract") else setOf("add","subtract","multiply"),operations)
        }
    }
    @Test fun allSequenceAndRoundBoundariesCompleteOnlyAfterLastAnswer() {
        for(count in listOf(4,6,25)) for(rounds in listOf(1,2,10)) {
            val settings=JSONObject().put("dismissTask","sequence").put("sequenceNumberCount",count).put("sequenceRounds",rounds)
            val state=JSONObject().put("phase","task").put("progress",0)
            val tasks=OrbitStrongTasks.create(settings,Random(5));OrbitStrongTasks.initialize(state,tasks)
            assertEquals(rounds,tasks.length())
            for(round in 0 until rounds) {
                val q=tasks.getJSONObject(round);val values=q.getJSONArray("numbers")
                assertEquals((1..count).toSet(),(0 until values.length()).map { values.getInt(it) }.toSet())
                for(n in 1..count) {
                    val saved=tasks.toString();OrbitStrongTasks.answer(state,n+100)
                    assertEquals(round,state.getInt("taskIndex"));assertEquals(n-1,state.getInt("taskProgress"));assertEquals(saved,tasks.toString())
                    OrbitStrongTasks.answer(state,n)
                    assertEquals(if(round==rounds-1 && n==count) "completed" else "task",state.getString("phase"))
                }
            }
            assertEquals(count*rounds,state.getInt("progress"))
        }
    }
    @Test fun mixedTasksSurvivePersistenceAndWrongAnswers() {
        val types=mutableSetOf<String>()
        for(seed in 0L..40L) {
            val settings=JSONObject().put("dismissTask","mixed").put("mixedRounds",10).put("sequenceNumberCount",25).put("arithmeticAnswerMode","choice6")
            var state=JSONObject().put("phase","task").put("progress",0).put("answerDeadline",123456)
            OrbitStrongTasks.initialize(state,OrbitStrongTasks.create(settings,Random(seed)))
            val tasks=state.getJSONArray("tasks");assertEquals(10,tasks.length())
            for(index in 0 until tasks.length()) {
                val q=tasks.getJSONObject(index);val type=q.getString("type");types.add(type)
                val inputs=if(type=="sequence") (1..25).toList() else listOf(OrbitStrongTasks.arithmeticAnswer(q))
                for(input in inputs) {
                    state=JSONObject(state.toString());val snapshot=state.getJSONArray("tasks").toString()
                    OrbitStrongTasks.answer(state,-1);assertEquals(index,state.getInt("taskIndex"));assertEquals(snapshot,state.getJSONArray("tasks").toString())
                    OrbitStrongTasks.answer(state,input);assertEquals(123456,state.getInt("answerDeadline"))
                }
            }
            assertEquals("completed",state.getString("phase"))
        }
        assertEquals(setOf("sequence","arithmetic"),types)
    }
    @Test fun defaultsAndMalformedCountsAreBounded() {
        assertEquals(2,OrbitStrongTasks.create(JSONObject()).length())
        for(value in listOf(-100,100)) {
            val tasks=OrbitStrongTasks.create(JSONObject().put("dismissTask","sequence").put("sequenceRounds",value).put("sequenceNumberCount",value))
            assertEquals(if(value<0) 1 else 10,tasks.length())
            assertEquals(if(value<0) 4 else 25,tasks.getJSONObject(0).getInt("numberCount"))
        }
    }
}
