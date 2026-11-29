<?xml version="1.0" encoding="UTF-8"?>
<tileset version="1.10" tiledversion="1.10.2" name="castle" tilewidth="8" tileheight="8" tilecount="32" columns="8">
 <image source="tiles.png" width="64" height="32"/>
 <tile id="1">
  <properties>
   <property name="solid" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="2">
  <properties>
   <property name="solid" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="3">
  <properties>
   <property name="ladder" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="4">
  <properties>
   <property name="ladder" type="bool" value="true"/>
   <property name="platform" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="5">
  <properties>
   <property name="platform" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="6">
  <properties>
   <property name="hazard" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="7">
  <animation>
   <frame tileid="7" duration="133"/>
   <frame tileid="22" duration="133"/>
   <frame tileid="24" duration="133"/>
   <frame tileid="26" duration="133"/>
  </animation>
 </tile>
 <tile id="8">
  <animation>
   <frame tileid="8" duration="133"/>
   <frame tileid="23" duration="133"/>
   <frame tileid="25" duration="133"/>
   <frame tileid="27" duration="133"/>
  </animation>
 </tile>
 <tile id="10">
  <properties>
   <property name="solid" type="bool" value="true"/>
   <property name="door" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="11">
  <properties>
   <property name="solid" type="bool" value="true"/>
   <property name="door" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="12">
  <properties>
   <property name="pickup" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="13">
  <properties>
   <property name="pickup" type="bool" value="true"/>
   <property name="key" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="14">
  <properties>
   <property name="exit" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="31">
  <properties>
   <property name="solid" type="bool" value="true"/>
  </properties>
 </tile>
</tileset>
